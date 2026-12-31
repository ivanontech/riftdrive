#pragma once
#import "PointerLane.h"
#include <functional>
#include <utility>
#include <vector>
// Menu shortcuts of one app, read from its live menu bar, so shortcuts the owner
// changed in System Settings should appear as they are now. Reading presses nothing.
namespace cfmenu {
struct Item { NSString *path=nil,*title=nil,*keys=nil,*identifier=nil; bool enabled=false; id element=nil; };

// nil when the shortcut is absent or not fully understood; never a guess.
inline NSString *keys(NSString *ch,NSNumber *vk,NSNumber *mods) {
    static NSDictionary<NSNumber *,NSString *> *const named=@{
        @(kVK_Space):@"Space",@(kVK_Return):@"↩",@(kVK_Tab):@"⇥",@(kVK_Delete):@"⌫",@(kVK_ForwardDelete):@"⌦",@(kVK_Escape):@"⎋",
        @(kVK_LeftArrow):@"←",@(kVK_RightArrow):@"→",@(kVK_UpArrow):@"↑",@(kVK_DownArrow):@"↓",@(kVK_Home):@"↖",@(kVK_End):@"↘",@(kVK_PageUp):@"⇞",@(kVK_PageDown):@"⇟",
        @(kVK_F1):@"F1",@(kVK_F2):@"F2",@(kVK_F3):@"F3",@(kVK_F4):@"F4",@(kVK_F5):@"F5",@(kVK_F6):@"F6",
        @(kVK_F7):@"F7",@(kVK_F8):@"F8",@(kVK_F9):@"F9",@(kVK_F10):@"F10",@(kVK_F11):@"F11",@(kVK_F12):@"F12"};
    unsigned m=mods.unsignedIntValue;
    if(!mods || (m & ~15u)) return nil;
    NSString *key=nil;
    if(ch.length==1) {
        unichar c=[ch characterAtIndex:0];
        if(c>32 && c!=127 && !(c>=0xE000 && c<=0xF8FF)) key=ch.uppercaseString;
    }
    if(!key && vk) key=named[vk];
    if(!key) return nil;
    return [NSString stringWithFormat:@"%@%@%@%@%@",m&kAXMenuItemModifierControl?@"⌃":@"",m&kAXMenuItemModifierOption?@"⌥":@"",
        m&kAXMenuItemModifierShift?@"⇧":@"",m&kAXMenuItemModifierNoCommand?@"":@"⌘",key];
}

inline NSArray *values(id element,NSArray *names) {
    AXUIElementRef e=(__bridge AXUIElementRef)element;
    AXUIElementSetMessagingTimeout(e,0.25f);
    CFArrayRef out=nullptr;
    AXError error=AXUIElementCopyMultipleAttributeValues(e,(__bridge CFArrayRef)names,AXCopyMultipleAttributeOptions(0),&out);
    NSArray *a=CFBridgingRelease(out);
    return error==kAXErrorSuccess && a.count==names.count?a:nil;
}
template<class T> T *as(id v,Class c) { return [v isKindOfClass:c]?(T *)v:nil; }

struct Scan { std::vector<Item> items; NSString *problem=nil; };
// Off the main thread. Skips the Apple menu (recent items) and drops every title that
// has no shortcut before it is kept, since those can be page, file or window names.
inline Scan scan(pid_t pid,const std::function<bool()> &live) {
    Scan r;
    if(pid<=0 || pid==getpid()) { r.problem=@"Choose another app"; return r; }
    if(!AXIsProcessTrusted()) { r.problem=@"Accessibility is off · not requested"; return r; }
    const double end=NSProcessInfo.processInfo.systemUptime+3;
    id app=CFBridgingRelease(AXUIElementCreateApplication(pid));
    NSArray *top=values(app,@[(__bridge NSString *)kAXMenuBarAttribute]);
    id bar=top.firstObject;
    if(!bar || CFGetTypeID((__bridge CFTypeRef)bar)!=AXUIElementGetTypeID()) { r.problem=@"This app's menus can't be read"; return r; }
    NSArray *names=@[(__bridge NSString *)kAXChildrenAttribute,(__bridge NSString *)kAXTitleAttribute,(__bridge NSString *)kAXMenuItemCmdCharAttribute,
        (__bridge NSString *)kAXMenuItemCmdVirtualKeyAttribute,(__bridge NSString *)kAXMenuItemCmdModifiersAttribute,(__bridge NSString *)kAXEnabledAttribute,
        (__bridge NSString *)kAXIdentifierAttribute,(__bridge NSString *)kAXRoleAttribute];
    struct Node { id element; NSString *path; int depth; };
    std::vector<Node> todo;
    NSArray *menus=as<NSArray>(values(bar,@[(__bridge NSString *)kAXChildrenAttribute]).firstObject,NSArray.class);
    for(NSUInteger i=menus.count;i-->1;) todo.push_back({menus[i],@"",0});
    int seen=0;
    while(!todo.empty()) {
        if(!live()) return {{},@"Stopped"};
        if(++seen>1500 || NSProcessInfo.processInfo.systemUptime>end) { r.problem=@"Partial list · this app has too many menus or was slow"; return r; }
        Node n=todo.back(); todo.pop_back();
        NSArray *v=values(n.element,names);
        if(!v) { r.problem=@"Partial list · some menus didn't answer"; continue; }
        NSString *title=as<NSString>(v[1],NSString.class),*role=as<NSString>(v[7],NSString.class);
        NSString *path=n.path;
        if([role isEqual:(__bridge NSString *)kAXMenuItemRole]) {
            NSString *k=keys(as<NSString>(v[2],NSString.class),as<NSNumber>(v[3],NSNumber.class),as<NSNumber>(v[4],NSNumber.class));
            // Apps number their open windows and tabs; don't keep those names.
            unichar last=k.length?[k characterAtIndex:k.length-1]:0;
            if(k && title.length) r.items.push_back({path,last>='0' && last<='9'?@"(numbered item)":title,k,as<NSString>(v[6],NSString.class),as<NSNumber>(v[5],NSNumber.class).boolValue==YES,n.element});
        }
        NSArray *kids=as<NSArray>(v[0],NSArray.class);
        if(kids.count && n.depth<6) {
            if(title.length && ![role isEqual:(__bridge NSString *)kAXMenuRole]) path=path.length?[NSString stringWithFormat:@"%@ › %@",path,title]:title;
            for(NSUInteger i=kids.count;i-->0;) todo.push_back({kids[i],path,n.depth+1});
        }
    }
    return r;
}

// One reviewed menu command, chosen from the menu instead of synthesising its shortcut:
// it is bound to one item of one process and follows a customised shortcut automatically.
// First and only command: Select All. It changes no text and its effect can be read back.
inline bool allowed(NSString *identifier) { return [identifier isEqual:@"selectAll:"]; }

struct Review {
    cfkeys::Target target;
    NSString *identifier=nil,*title=nil,*keys=nil;
    uint64_t generation=0;
    double at=0;
    bool valid() const { return target.valid() && allowed(identifier) && title.length && generation && at>0; }
    bool matches(const Review &b) const {
        return valid() && b.valid() && target.matches(b.target) && generation==b.generation && at==b.at &&
            [identifier isEqual:b.identifier] && [title isEqual:b.title] && (keys==b.keys || [keys isEqual:b.keys]);
    }
};
// Exactly one enabled match, or nothing.
inline const Item *unique(const std::vector<Item> &items,NSString *identifier) {
    const Item *hit=nullptr;
    for(auto &i:items) if([i.identifier isEqual:identifier]) { if(hit) return nullptr; hit=&i; }
    return hit && hit->enabled?hit:nullptr;
}
class Command {
    const Review pin;
    enum Phase { fresh, checking, committed, stopped };
    std::atomic<Phase> phase{fresh};
public:
    explicit Command(Review r):pin(r) {}
    void cancel() noexcept { phase.exchange(stopped); }
    // Same contract as cfpoint::Action. read() returns a freshly validated Review, empty on any failure.
    template<class Port,class Read,class Live>
    cfpoint::Outcome issue(bool confirmed,cfkeys::Activity baseline,Port &p,Read read,Live live) {
        Phase expected=fresh;
        if(!phase.compare_exchange_strong(expected,checking)) return cfpoint::Outcome::consumed;
        if(!confirmed || !pin.valid() || !live() || !p.ready(pin,baseline) || !p.find(pin,[&]{ return phase.load()==checking && live(); }) ||
           phase.load()!=checking || !pin.matches(read()) || !p.ready(pin,baseline) || !live()) return cfpoint::Outcome::refused;
        expected=checking;
        if(!phase.compare_exchange_strong(expected,committed)) return cfpoint::Outcome::refused;
        p.press();
        return cfpoint::Outcome::inspect; // AXPress success is not proof of effect; read the selection back.
    }
};
class Menu {
    friend class Command;
    NSRunningApplication *app;
    id item=nil;
    // The shared probe also requires event-posting access, which AXPress itself does not need.
    bool ready(const Review &r,const cfkeys::Activity &b) const {
        return app && !app.terminated && app.processIdentifier==r.target.pid && cfkeys::MacPair::probe(r.target,app).ready(b,r.at);
    }
    template<class Live> bool find(const Review &r,Live live) {
        auto s=scan(r.target.pid,live);
        if(s.problem) return false;
        const Item *i=unique(s.items,r.identifier);
        if(!i || ![i->title isEqual:r.title] || ![i->keys isEqual:r.keys]) return false;
        item=i->element; return true;
    }
    void press() noexcept { AXUIElementPerformAction((__bridge AXUIElementRef)item,kAXPressAction); }
public:
    explicit Menu(NSRunningApplication *selected):app(selected) {}
};
// Readback: text unchanged and all of it selected.
template<class Snap> bool selectedAll(const Snap &before,const Snap &after) {
    return before.pid==after.pid && before.windowID==after.windowID && [after.value isEqual:before.value] &&
        after.value.length && after.selection.location==0 && after.selection.length==after.value.length;
}
}
