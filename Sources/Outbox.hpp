// Outbox: durable, no-duplicate queue core for typed and spoken questions (text only).
// A question that MAY have reached the provider is never resent automatically: it becomes
// `uncertain` and only an explicit approveAgain() (or an edit + approve) makes it sendable again.
#pragma once
#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace od {

enum class Origin { typed, voice };
enum class State { review, ready, sending, uncertain };
struct Item { uint64_t id; std::string text; Origin origin; State state; int64_t created; uint32_t attempt; };
struct Gate { bool online, connected, billing; };
struct Claim { uint64_t id; uint32_t attempt; std::string text; };
enum class Outcome { answered, notSent, uncertain };

class Outbox {
public:
  static constexpr size_t maxBytes = 4000, maxItems = 50;

  std::optional<uint64_t> add(std::string text, Origin origin, int64_t now, std::string* why) {
    try {
      text = trim(text);
      if (!valid(text, why)) return std::nullopt;
      if (origin != Origin::typed && origin != Origin::voice) { no(why, "unknown origin"); return std::nullopt; }
      if (items_.size() >= maxItems) { no(why, "queue is full"); return std::nullopt; }
      if (next_ == UINT64_MAX) { no(why, "ids exhausted"); return std::nullopt; }
      items_.push_back(Item{next_, std::move(text), origin, State::review, now, 0});
      return next_++;
    } catch (...) { no(why, "out of memory"); return std::nullopt; }
  }

  bool edit(uint64_t id, std::string text, std::string* why) {
    Item* it = find(id);
    if (!it) return no(why, "no such item");
    if (it->state == State::sending) return no(why, "being sent");
    try { text = trim(text); } catch (...) { return no(why, "out of memory"); }
    if (!valid(text, why)) return false;
    it->text.swap(text);
    it->state = State::review;
    return true;
  }

  bool approve(uint64_t id) { return shift(id, State::review, State::ready); }
  // The caller has acknowledged that the provider may receive this question twice.
  bool approveAgain(uint64_t id) { return shift(id, State::uncertain, State::ready); }

  bool discard(uint64_t id) {
    for (size_t i = 0; i < items_.size(); ++i)
      if (items_[i].id == id) {
        if (items_[i].state == State::sending) return false;
        items_.erase(items_.begin() + std::ptrdiff_t(i));
        return true;
      }
    return false;
  }

  // next_ is kept so ids never repeat; that is also what makes an outstanding claim stale.
  void clear() { items_.clear(); }

  std::optional<Claim> claim(Gate g) {
    if (paused_ || !g.online || !g.connected || !g.billing || count(State::sending)) return std::nullopt;
    for (Item& it : items_) {
      if (it.state != State::ready) continue;
      if (it.attempt == UINT32_MAX) return std::nullopt;  // never let id+attempt wrap and repeat
      try {
        Claim c{it.id, it.attempt + 1, it.text};  // copy first so a failed allocation changes nothing
        it.state = State::sending;
        it.attempt = c.attempt;
        return c;
      } catch (...) { return std::nullopt; }
    }
    return std::nullopt;
  }

  bool resolve(const Claim& c, Outcome o, std::string reason) {
    Item* it = find(c.id);
    if (!it || it->state != State::sending || it->attempt != c.attempt) return false;
    switch (o) {
    case Outcome::answered: items_.erase(items_.begin() + (it - items_.data())); return true;
    case Outcome::notSent: it->state = State::ready; pause(std::move(reason), "send failed"); return true;
    case Outcome::uncertain: it->state = State::uncertain; pause(std::move(reason), "send interrupted"); return true;
    }
    return false;
  }

  void hold(std::string reason) {
    for (Item& it : items_) {
      if (it.state == State::ready) it.state = State::review;
      else if (it.state == State::sending) it.state = State::uncertain;
    }
    pause(std::move(reason), "on hold");
  }

  // A newer question goes first: earlier ones that never left wait for review. Nothing being sent or uncertain changes.
  size_t aside() {
    size_t n = 0;
    for (Item& it : items_) if (it.state == State::ready) { it.state = State::review; ++n; }
    return n;
  }
  void resume() { paused_ = false; reason_.clear(); }
  bool paused() const { return paused_; }
  const std::string& reason() const { return reason_; }
  const std::vector<Item>& items() const { return items_; }
  size_t count(State s) const {
    size_t n = 0;
    for (const Item& it : items_) n += it.state == s;
    return n;
  }

  std::string status(Gate g) const {
    try {
      if (items_.empty()) return "Queue empty";
      std::string s;
      auto part = [&](size_t n, const std::string& what) {
        if (!n) return;
        if (!s.empty()) s += " \xC2\xB7 ";
        s += num(n) + " " + what;
      };
      part(count(State::review), "to review");
      part(count(State::sending), "sending");
      part(count(State::ready), paused_ ? "paused (" + reason_ + ")"
                                : !g.online ? "waiting for network"
                                : !g.connected ? "waiting for connection"
                                : !g.billing ? "waiting for billing confirmation"
                                : count(State::sending) ? "queued" : "ready to send");
      part(count(State::uncertain), "may have been sent");
      return s;
    } catch (...) { return std::string(); }
  }

  // Layout (little-endian): "ODOB" u32 version=1, u64 nextId, u32 count,
  // count x {u64 id, u8 origin, u8 state, i64 created, u32 attempt, u32 len, len bytes}, u64 FNV-1a of all prior bytes.
  std::string serialize() const {
    try {
      std::string b = "ODOB";
      put(b, 1, 4); put(b, next_, 8); put(b, items_.size(), 4);
      for (const Item& it : items_) {
        put(b, it.id, 8); put(b, uint64_t(it.origin), 1); put(b, uint64_t(it.state), 1);
        put(b, uint64_t(it.created), 8); put(b, it.attempt, 4); put(b, it.text.size(), 4);
        b += it.text;
      }
      put(b, fnv(b, b.size()), 8);
      return b;
    } catch (...) { return std::string(); }
  }

  static bool restore(const std::string& b, Outbox& out, std::string* why) {
    try {
      if (b.size() < 28 || b.compare(0, 4, "ODOB") != 0) return no(why, "not an outbox");
      const size_t end = b.size() - 8;
      if (get(b, end, 8) != fnv(b, end)) return no(why, "checksum mismatch");
      if (get(b, 4, 4) != 1) return no(why, "unsupported version");
      const uint64_t next = get(b, 8, 8), n = get(b, 16, 4);
      if (n > maxItems) return no(why, "too many items");
      Outbox t;
      uint64_t maxId = 0;
      size_t p = 20;
      for (uint64_t k = 0; k < n; ++k) {
        if (end - p < 26) return no(why, "truncated item");
        Item it{};
        it.id = get(b, p, 8);
        const uint64_t o = get(b, p + 8, 1), s = get(b, p + 9, 1), c = get(b, p + 10, 8);
        it.created = c <= uint64_t(INT64_MAX) ? int64_t(c) : -int64_t(~c) - 1;  // avoid impl-defined narrowing
        it.attempt = uint32_t(get(b, p + 18, 4));
        const uint64_t len = get(b, p + 22, 4);
        p += 26;
        if (o > 1 || s > 3) return no(why, "bad origin or state");
        if (len > maxBytes || end - p < len) return no(why, "bad text length");
        it.text.assign(b, p, size_t(len));
        p += size_t(len);
        if (it.text != trim(it.text)) return no(why, "untrimmed text");
        if (!valid(it.text, why)) return false;
        if (it.id == 0 || t.find(it.id)) return no(why, "bad or duplicate id");
        it.origin = Origin(o);
        it.state = s == 1 ? State::review : s == 2 ? State::uncertain : State(s);
        if (it.id > maxId) maxId = it.id;
        t.items_.push_back(std::move(it));
      }
      if (p != end) return no(why, "trailing bytes");
      if (next <= maxId || next == 0) return no(why, "id counter behind items");
      t.next_ = next > out.next_ ? next : out.next_;
      out = std::move(t);
      return true;
    } catch (...) { return no(why, "out of memory"); }
  }

private:
  std::vector<Item> items_;
  uint64_t next_ = 1;
  bool paused_ = false;
  std::string reason_;

  Item* find(uint64_t id) {
    for (Item& it : items_) if (it.id == id) return &it;
    return nullptr;
  }
  bool shift(uint64_t id, State from, State to) {
    Item* it = find(id);
    if (!it || it->state != from) return false;
    it->state = to;
    return true;
  }
  void pause(std::string r, const char* fallback) noexcept {
    paused_ = true;
    try {
      for (char& ch : r) if (uint8_t(ch) < 0x20 || ch == 0x7F) ch = ' ';  // keep status() on one line
      reason_ = r.empty() ? std::string(fallback) : std::move(r);
    } catch (...) { reason_.clear(); }
  }
  static bool no(std::string* why, const char* m) noexcept {
    if (why) { try { *why = m; } catch (...) {} }
    return false;
  }
  static bool ws(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\v' || c == '\f'; }
  static std::string trim(const std::string& s) {
    size_t a = 0, e = s.size();
    while (a < e && ws(s[a])) ++a;
    while (e > a && ws(s[e - 1])) --e;
    return s.substr(a, e - a);
  }
  // Expects trimmed text. Strict UTF-8: no overlongs, surrogates or > U+10FFFF; C0/C1/DEL rejected except \n \t.
  static bool valid(const std::string& t, std::string* why) {
    if (t.empty()) return no(why, "empty");
    if (t.size() > maxBytes) return no(why, "too long");
    if (t[0] == '/') return no(why, "starts with '/'");
    for (size_t i = 0, n = t.size(); i < n;) {
      uint32_t c = uint8_t(t[i]);
      if (c < 0x80) {
        if ((c < 0x20 && c != '\n' && c != '\t') || c == 0x7F) return no(why, "control character");
        ++i;
        continue;
      }
      const size_t len = c >= 0xF0 ? 4 : c >= 0xE0 ? 3 : 2;
      if (c < 0xC2 || c > 0xF4 || n - i < len) return no(why, "invalid UTF-8");
      c &= 0x7Fu >> len;
      for (size_t k = 1; k < len; ++k) {
        const uint32_t x = uint8_t(t[i + k]);
        if ((x & 0xC0) != 0x80) return no(why, "invalid UTF-8");
        c = (c << 6) | (x & 0x3F);
      }
      if ((len == 3 && (c < 0x800 || (c >= 0xD800 && c <= 0xDFFF))) || (len == 4 && (c < 0x10000 || c > 0x10FFFF)))
        return no(why, "invalid UTF-8");
      if (c <= 0x9F) return no(why, "control character");
      i += len;
    }
    return true;
  }
  static std::string num(size_t n) {
    std::string d;
    do { d.insert(d.begin(), char('0' + n % 10)); n /= 10; } while (n);
    return d;
  }
  static void put(std::string& b, uint64_t v, int n) {
    for (int i = 0; i < n; ++i) b.push_back(char((v >> (8 * i)) & 0xFF));
  }
  static uint64_t get(const std::string& b, size_t at, size_t n) {
    uint64_t v = 0;
    for (size_t i = 0; i < n; ++i) v |= uint64_t(uint8_t(b[at + i])) << (8 * i);
    return v;
  }
  // FNV-1a steps are bijective in the state, so any single changed byte always changes the result.
  static uint64_t fnv(const std::string& b, size_t n) {
    uint64_t h = 1469598103934665603ull;
    for (size_t i = 0; i < n; ++i) { h ^= uint8_t(b[i]); h *= 1099511628211ull; }
    return h;
  }
};

}  // namespace od
