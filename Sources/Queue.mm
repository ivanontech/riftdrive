// LocalQueue: main-thread Objective-C wrapper over od::Outbox with optional local storage.
// A question that may have been sent is never resent automatically: only approve: on an
// uncertain item (approveAgain) or edit + approve makes it sendable again.
// Storage is ~/Library/Application Support/<bundle ID>/queue.bin, encrypted by the app's Vault (seal and open below).
// Without them nothing is written.
#import "Bridge.h"
#include "Outbox.hpp"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <optional>
#include <string>

NS_ASSUME_NONNULL_BEGIN

static const char *const kFile = "queue.bin";
static const char *const kTempPrefix = "queue.bin.";
static const char *const kTempSuffix = ".tmp";
// Largest valid file: header + count + every item at full size + checksum.
static const size_t kMaxFile = 4 + 4 + 8 + 4 + od::Outbox::maxItems * (8 + 1 + 1 + 8 + 4 + 4 + od::Outbox::maxBytes) + 8;

static NSData *_Nullable (^gSeal)(NSData *) = nil;
static NSData *_Nullable (^gOpen)(NSData *) = nil;
static const size_t kSealExtra = 64;
static bool isSealed(const std::string &b) { return b.compare(0, 4, "ODV1") == 0; }

static void assertMain() { dispatch_assert_queue(dispatch_get_main_queue()); }

static NSString *plain(const std::string &why) {
  if (why == "empty") return @"Type a question first.";
  if (why == "too long") return [NSString stringWithFormat:@"That question is too long. The limit is %zu bytes.", od::Outbox::maxBytes];
  if (why == "starts with '/'") return @"A question can't start with '/'.";
  if (why == "queue is full") return [NSString stringWithFormat:@"Too many questions are waiting (%zu).", od::Outbox::maxItems];
  if (why == "control character") return @"The question contains a hidden control character. Remove it and try again.";
  if (why == "invalid UTF-8") return @"The question contains text that can't be read.";
  if (why == "being sent") return @"That question is being sent right now.";
  if (why == "no such item") return @"That question is no longer waiting.";
  if (why == "out of memory") return @"Not enough memory to do that.";
  if (why == "ids exhausted") return @"No more questions can wait. Tasks > Forget All Tasks makes room.";
  return @"That didn't work. Nothing was changed.";
}

static std::optional<std::string> bytes(NSString *text) {
  NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
  if (!d) return std::nullopt;
  try { return std::string(static_cast<const char *>(d.bytes), d.length); } catch (...) { return std::nullopt; }
}

static NSString *string(const std::string &s) {
  return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding] ?: @"";
}

// ---- storage -------------------------------------------------------------------------

static NSURL *_Nullable storeURL(BOOL create) {
  NSURL *base = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask
                                            appropriateForURL:nil create:create error:nil];
  // The same rule as OwnStore.swift.
  return [base URLByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier ?: @"riftdrive-no-id" isDirectory:YES];
}

// Returns an fd for the store directory, refusing anything that is not a real directory owned
// by this user. *absent is set when it simply does not exist yet.
static int openStore(BOOL create, bool *_Nullable absent) {
  if (absent) *absent = false;
  NSURL *dir = storeURL(create);
  if (!dir) return -1;
  const char *p = dir.fileSystemRepresentation;
  if (create && mkdir(p, 0700) != 0 && errno != EEXIST) return -1;
  int fd = open(p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0) {
    if (errno == ENOENT && absent) *absent = true;
    return -1;
  }
  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != geteuid()) { close(fd); return -1; }
  if (create) {
    if ((st.st_mode & 0077) && fchmod(fd, 0700) != 0) { close(fd); return -1; }
    [dir setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];  // the file is also excluded below
  }
  return fd;
}

static bool safeTarget(const struct stat &st) { return S_ISREG(st.st_mode) && st.st_uid == geteuid(); }

static bool isTemp(const char *name) {
  const size_t n = strlen(name), a = strlen(kTempPrefix), b = strlen(kTempSuffix);
  return n > a + b && !strncmp(name, kTempPrefix, a) && !strcmp(name + n - b, kTempSuffix);
}

typedef NS_ENUM(NSInteger, ReadResult) { ReadAbsent, ReadOK, ReadPlain, ReadUnsafe, ReadLocked, ReadBad };  // ReadPlain: fine, but not encrypted yet

// Reads and restores the saved queue into box. On anything but ReadOK, box is unchanged and
// the file is not touched.
static ReadResult readSaved(od::Outbox &box) {
  bool absent = false;
  int dfd = openStore(NO, &absent);
  if (dfd < 0) return absent ? ReadAbsent : ReadUnsafe;
  struct stat ls;
  if (fstatat(dfd, kFile, &ls, AT_SYMLINK_NOFOLLOW) != 0) {
    const int e = errno;
    close(dfd);
    return e == ENOENT ? ReadAbsent : ReadBad;
  }
  if (!safeTarget(ls)) { close(dfd); return ReadUnsafe; }
  if (ls.st_size < 0 || size_t(ls.st_size) > kMaxFile + kSealExtra) { close(dfd); return ReadBad; }
  int fd = openat(dfd, kFile, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
  close(dfd);
  if (fd < 0) return ReadBad;
  struct stat st;
  if (fstat(fd, &st) != 0 || !safeTarget(st) || st.st_dev != ls.st_dev || st.st_ino != ls.st_ino) { close(fd); return ReadUnsafe; }
  std::string buf;
  try { buf.resize(kMaxFile + kSealExtra + 1); } catch (...) { close(fd); return ReadBad; }
  size_t got = 0;
  while (got < buf.size()) {
    ssize_t n = read(fd, &buf[got], buf.size() - got);
    if (n > 0) got += size_t(n);
    else if (n == 0) break;
    else if (errno != EINTR) { close(fd); return ReadBad; }
  }
  close(fd);
  if (got > kMaxFile + kSealExtra) return ReadBad;  // grew past the cap while reading
  buf.resize(got);
  const bool sealed = isSealed(buf);
  if (sealed) {
    NSData *d = gOpen ? gOpen([NSData dataWithBytes:buf.data() length:buf.size()]) : nil;
    if (!d) return ReadLocked;
    try { buf.assign(static_cast<const char *>(d.bytes), d.length); } catch (...) { return ReadBad; }
  }
  std::string why;
  return !od::Outbox::restore(buf, box, &why) ? ReadBad : sealed ? ReadOK : ReadPlain;
}

// Atomic replace: unique O_EXCL temp file in the same directory, full write, fsync, rename,
// fsync of the directory. The temp file is removed on any failure.
static bool writeSaved(const std::string &clear) {
  if (clear.empty() || !gSeal) return false;  // serialize() failed, or there is no way to encrypt
  NSData *box = gSeal([NSData dataWithBytes:clear.data() length:clear.size()]);
  if (!box) return false;
  std::string data;
  try { data.assign(static_cast<const char *>(box.bytes), box.length); } catch (...) { return false; }
  if (!isSealed(data)) return false;
  int dfd = openStore(YES, nullptr);
  if (dfd < 0) return false;
  struct stat ts;
  if (fstatat(dfd, kFile, &ts, AT_SYMLINK_NOFOLLOW) == 0 ? !safeTarget(ts) : errno != ENOENT) { close(dfd); return false; }
  char name[64];
  int fd = -1;
  for (int i = 0; i < 16 && fd < 0; ++i) {
    snprintf(name, sizeof name, "%s%08x%08x%s", kTempPrefix, arc4random(), arc4random(), kTempSuffix);
    fd = openat(dfd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0 && errno != EEXIST && errno != EINTR) break;
  }
  if (fd < 0) { close(dfd); return false; }
  bool ok = fchmod(fd, 0600) == 0;  // in case the umask removed owner bits
  for (size_t done = 0; ok && done < data.size();) {
    ssize_t n = write(fd, data.data() + done, data.size() - done);
    if (n > 0) done += size_t(n);
    else if (n < 0 && errno == EINTR) continue;
    else ok = false;
  }
  if (ok) {
    NSURL *dir = storeURL(NO);
    NSURL *tmp = [dir URLByAppendingPathComponent:@(name) isDirectory:NO];
    ok = tmp && [tmp setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
  }
  if (ok) {
    ok = fsync(fd) == 0;
    if (ok) (void)fcntl(fd, F_FULLFSYNC);  // stronger flush where the volume supports it
  }
  if (close(fd) != 0) ok = false;
  if (ok) ok = renameat(dfd, name, dfd, kFile) == 0;
  if (!ok) { unlinkat(dfd, name, 0); close(dfd); return false; }
  ok = fsync(dfd) == 0;
  close(dfd);
  return ok;
}

// Removes the saved file and any leftover temp files. Absent counts as success.
static bool deleteSaved() {
  bool absent = false;
  int dfd = openStore(NO, &absent);
  if (dfd < 0) return absent;
  bool ok = true;
  struct stat st;
  if (fstatat(dfd, kFile, &st, AT_SYMLINK_NOFOLLOW) == 0) {
    ok = !S_ISDIR(st.st_mode) && unlinkat(dfd, kFile, 0) == 0;  // a symlink is removed, never followed
  } else if (errno != ENOENT) ok = false;
  int scan = dup(dfd);
  if (scan >= 0) {
    if (DIR *d = fdopendir(scan)) {
      while (struct dirent *e = readdir(d))
        if (isTemp(e->d_name) && fstatat(dfd, e->d_name, &st, AT_SYMLINK_NOFOLLOW) == 0 && !S_ISDIR(st.st_mode))
          (void)unlinkat(dfd, e->d_name, 0);
      closedir(d);
    } else close(scan);
  }
  if (fsync(dfd) != 0) ok = false;
  close(dfd);
  return ok;
}

// ---- QueueItem ----------------------------------------------------------------------

@interface QueueItem ()
- (instancetype)initWithKey:(uint64_t)key attempt:(uint32_t)attempt text:(NSString *)text state:(QueueState)state voice:(BOOL)voice;
@end

@implementation QueueItem
- (instancetype)initWithKey:(uint64_t)key attempt:(uint32_t)attempt text:(NSString *)text state:(QueueState)state voice:(BOOL)voice {
  if ((self = [super init])) { _key = key; _attempt = attempt; _text = [text copy]; _state = state; _voice = voice; }
  return self;
}
@end

static QueueState bridge(od::State s) {
  switch (s) {
  case od::State::review: return QueueReview;
  case od::State::ready: return QueueReady;
  case od::State::sending: return QueueSending;
  case od::State::uncertain: return QueueUncertain;
  }
  return QueueUncertain;
}

// ---- LocalQueue ---------------------------------------------------------------------

static NSString *const kSaveFailed = @"Couldn't save your waiting questions to disk. They are still here until you quit.";
static NSString *const kUnreadable = @"Your saved questions couldn't be read, so they were left as is. Tasks > Forget All Tasks removes it.";
static NSString *const kLocked = @"Your saved questions couldn't be unlocked with the Keychain key, so they were left as is. Tasks > Forget All Tasks removes it.";
static NSString *const kUnsafe = @"The file with your saved questions isn't a normal file owned by you, so it wasn't opened. Tasks > Forget All Tasks removes it.";
static NSString *const kNotMerged = @"Saved questions were found but not loaded because questions were already waiting. Tasks > Forget All Tasks removes it.";

@implementation LocalQueue {
  od::Outbox box;
  std::optional<od::Claim> claim;  // the one outstanding claim handed to the caller
  BOOL kept_, loaded;
  NSString *_Nullable loadFault;   // blocks keep:YES until clear
  NSString *_Nullable saveFault;
}

+ (void)sealWith:(NSData *_Nullable (^)(NSData *))seal openWith:(NSData *_Nullable (^)(NSData *))open { assertMain(); gSeal = [seal copy]; gOpen = [open copy]; }
- (NSArray<QueueItem *> *)items {
  assertMain();
  NSMutableArray<QueueItem *> *a = [NSMutableArray arrayWithCapacity:box.items().size()];
  for (const od::Item &it : box.items())
    [a addObject:[[QueueItem alloc] initWithKey:it.id attempt:it.attempt text:string(it.text) state:bridge(it.state)
                                          voice:it.origin == od::Origin::voice]];
  return [a copy];
}
- (BOOL)paused { assertMain(); return box.paused(); }
- (BOOL)kept { assertMain(); return kept_; }
- (nullable NSString *)fault { assertMain(); return loadFault ?: saveFault; }

// Saves when kept. Returns nil on success or when not kept, otherwise the fault.
- (nullable NSString *)save {
  if (!kept_) return nil;
  if (writeSaved(box.serialize())) { saveFault = nil; return nil; }
  saveFault = kSaveFailed;
  return saveFault;
}

- (void)load {
  assertMain();
  if (loaded) return;  // restore only at launch, before any claim
  loaded = YES;
  if (!box.items().empty() || claim) {
    od::Outbox probe;
    if (readSaved(probe) != ReadAbsent) { kept_ = NO; loadFault = kNotMerged; }
    return;
  }
  switch (readSaved(box)) {
  case ReadAbsent: kept_ = NO; break;
  case ReadOK: kept_ = YES; break;  // restore() demotes ready to review and sending to uncertain
  case ReadPlain: kept_ = YES; [self save]; break;  // from an older build: encrypted from now on
  case ReadLocked: kept_ = NO; loadFault = kLocked; break;
  case ReadUnsafe: kept_ = NO; loadFault = kUnsafe; break;
  case ReadBad: kept_ = NO; loadFault = kUnreadable; break;
  }
}

- (nullable NSString *)add:(NSString *)text voice:(BOOL)voice approve:(BOOL)approve {
  assertMain();
  auto t = bytes(text);
  if (!t) return @"The question contains text that can't be read.";
  std::string why;
  auto key = box.add(std::move(*t), voice ? od::Origin::voice : od::Origin::typed, int64_t(time(nullptr)), &why);
  if (!key) return plain(why);
  if (approve && !box.approve(*key)) {
    box.discard(*key);
    return @"That question couldn't be approved, so it was not added.";
  }
  // An error must mean "not added", or the caller would keep the text and add it twice.
  if ([self save]) { box.discard(*key); return @"Couldn't save to disk, so the question was not added."; }
  return nil;
}

- (nullable NSString *)edit:(uint64_t)key text:(NSString *)text {
  assertMain();
  auto t = bytes(text);
  if (!t) return @"The question contains text that can't be read.";
  std::string why;
  if (!box.edit(key, std::move(*t), &why)) return plain(why);
  return [self save];
}

- (const od::Item *_Nullable)find:(uint64_t)key {
  for (const od::Item &it : box.items()) if (it.id == key) return &it;
  return nullptr;
}

- (nullable NSString *)approve:(uint64_t)key {
  assertMain();
  const od::Item *it = [self find:key];
  if (!it) return plain("no such item");
  switch (it->state) {
  case od::State::ready: return nil;
  case od::State::sending: return plain("being sent");
  case od::State::review: if (!box.approve(key)) return plain(""); break;
  // The user explicitly accepts that the provider may get this question twice.
  case od::State::uncertain: if (!box.approveAgain(key)) return plain(""); break;
  }
  return [self save];
}

- (nullable NSString *)discard:(uint64_t)key {
  assertMain();
  const od::Item *it = [self find:key];
  if (!it) return plain("no such item");
  if (it->state == od::State::sending) return @"That question is being sent and can't be removed now. Press Stop first.";
  if (!box.discard(key)) return plain("");
  return [self save];
}

- (nullable NSString *)clear {
  assertMain();
  box.clear();       // ids keep counting, so any outstanding claim is stale
  claim.reset();
  if (deleteSaved()) {
    kept_ = NO; loadFault = nil; saveFault = nil;
    return nil;
  }
  // Could not delete: if we own a kept file, at least overwrite it with the empty queue so no
  // question text stays on disk. kept_ stays YES because a saved file is still in use.
  if (kept_ && writeSaved(box.serialize())) { saveFault = nil; return @"Couldn't delete the file with your waiting questions, but it is now empty."; }
  saveFault = @"Couldn't delete the file with your waiting questions.";
  return saveFault;
}

- (nullable NSString *)keep:(BOOL)on {
  assertMain();
  if (on) {
    if (loadFault) return @"Your saved questions have a problem. Use Tasks > Forget All Tasks first.";
    if (kept_) return [self save];
    kept_ = YES;
    if (![self save]) return nil;
    kept_ = NO;
    (void)deleteSaved();  // never leave a half-kept file behind
    return saveFault;
  }
  if (!kept_) return nil;  // a damaged file is left untouched until clear
  if (deleteSaved()) { kept_ = NO; saveFault = nil; return nil; }
  saveFault = @"Couldn't delete your saved questions. They are still kept.";
  return saveFault;  // kept_ stays YES: the file still exists and stays up to date
}

- (void)hold:(NSString *)reason {
  assertMain();
  auto r = bytes(reason);
  box.hold(r ? std::move(*r) : std::string());  // sending becomes uncertain, never ready
  claim.reset();
  [self save];
}

- (NSInteger)setAside { assertMain(); size_t n = box.aside(); if (n) [self save]; return NSInteger(n); }

- (void)resume {
  assertMain();
  box.resume();  // paused state is not stored, so there is nothing to save
}

- (nullable QueueItem *)claimOnline:(BOOL)online connected:(BOOL)connected billing:(BOOL)billing {
  assertMain();
  if (claim) return nil;  // one question at a time
  auto c = box.claim(od::Gate{online == YES, connected == YES, billing == YES});
  if (!c) return nil;
  // WRITE-AHEAD: the sending state must be on disk before anything can leave this Mac.
  if (kept_ && [self save]) {
    box.resolve(*c, od::Outcome::notSent, "Couldn't save to disk, so nothing was sent");
    [self save];  // best effort; a stored "sending" restores as "may have been sent"
    return nil;
  }
  claim = *c;
  const od::Item *it = [self find:c->id];
  return [[QueueItem alloc] initWithKey:c->id attempt:c->attempt text:string(c->text) state:QueueSending
                                  voice:it && it->origin == od::Origin::voice];
}

- (void)resolve:(QueueItem *)item outcome:(QueueOutcome)outcome reason:(NSString *)reason {
  assertMain();
  if (!claim || claim->id != item.key || claim->attempt != item.attempt) return;  // stale (cleared, held or never issued)
  od::Claim c = *claim;
  claim.reset();
  od::Outcome o = outcome == QueueAnswered ? od::Outcome::answered
                : outcome == QueueNotSent ? od::Outcome::notSent : od::Outcome::uncertain;
  auto r = bytes(reason);
  if (box.resolve(c, o, r ? std::move(*r) : std::string())) [self save];
}

- (NSString *)statusOnline:(BOOL)online connected:(BOOL)connected billing:(BOOL)billing {
  assertMain();
  std::string s = box.status(od::Gate{online == YES, connected == YES, billing == YES});
  NSString *status = s.empty() ? @"Queue status unavailable" : string(s);
  NSString *f = self.fault;
  return f ? [NSString stringWithFormat:@"%@ \u00B7 %@", status, f] : status;
}
@end

NS_ASSUME_NONNULL_END
