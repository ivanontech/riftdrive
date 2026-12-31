#pragma once
#import <Cocoa/Cocoa.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#include <array>
#include <atomic>
#include <cmath>

namespace cfkeys {
// Caller owns one serialized lane. Only cancel() may race issue()/verify().
// The reader returns nil tokens unless its full selected-window policy passes.
struct Target {
    pid_t pid=0;
    CGWindowID window=0;
    id axWindow=nil, field=nil;
    bool valid() const { return pid>0 && window && axWindow && field; }
    bool matches(const Target &b) const {
        return valid() && b.valid() && pid==b.pid && window==b.window &&
            CFEqual((__bridge CFTypeRef)axWindow,(__bridge CFTypeRef)b.axWindow) &&
            CFEqual((__bridge CFTypeRef)field,(__bridge CFTypeRef)b.field);
    }
};
// Accept only snapshots already cleared by the context/identity gate.
// Deliberately require a trailing newline so no Return event is needed.
template<class Snap> Target checked(const Snap &s,bool contextPassed,NSString *suffix=@"") {
    if(!contextPassed || !s.trusted || !s.settable || !s.valueIsString || !suffix ||
       ![s.role isEqual:(__bridge NSString *)kAXTextAreaRole] ||
       (s.subrole && [s.subrole rangeOfString:@"Secure" options:NSCaseInsensitiveSearch].location!=NSNotFound)) return {};
    NSString *expected=[@"Clearframe test\n" stringByAppendingString:suffix];
    if(![s.value isEqualToString:expected] || !NSEqualRanges(s.selection,NSMakeRange(expected.length,0))) return {};
    return {s.pid,s.windowID,s.axWindow,s.element};
}
struct Activity {
    std::array<uint32_t,11> counts{};
    bool operator==(const Activity &b) const { return counts==b.counts; }
};
struct Status {
    bool trusted=false, post=false, secure=true, modifiers=true, front=false, focus=false;
    Activity activity;
    double now=0;
    bool ready(const Activity &baseline,double since) const {
        return trusted && post && !secure && !modifiers && front && focus && activity==baseline &&
            since>0 && now>=since && now-since<5.0;
    }
};
// No Return/Tab, shortcuts, raw keycodes, modifiers, selection replacement or clipboard.
inline bool allowed(NSString *s) {
    if(!s.length || s.length>20 || [s hasPrefix:@" "] || [s hasSuffix:@" "]) return false;
    NSCharacterSet *letters=NSCharacterSet.alphanumericCharacterSet;
    for(NSUInteger i=0;i<s.length;i++) {
        unichar c=[s characterAtIndex:i];
        if(c!=' ' && ![letters characterIsMember:c]) return false;
    }
    return true;
}
enum class Result { refused, awaitingReadback, uncertain, verified, consumed };
class Attempt {
    enum Phase { fresh, checking, committed, stopped, complete };
    std::atomic<Phase> phase{fresh};
    Target target;
    Activity baseline;
    double prepared, issued=0;
    NSString *line;
    bool pending=false;
    NSString *failure=nil;
    bool check(const Status &s,double since) {
        if(s.ready(baseline,since)) return true;
        if(!s.trusted) failure=@"Accessibility unavailable";
        else if(!s.post) failure=@"Post access unavailable";
        else if(s.secure) failure=@"Secure input active";
        else if(s.modifiers) failure=@"Held modifier or Caps Lock";
        else if(!s.front) failure=@"TextEdit not frontmost";
        else if(!s.focus) failure=@"Window or field focus changed";
        else if(!(s.activity==baseline)) {
            auto &a=s.activity.counts; auto &b=baseline.counts;
            failure=[NSString stringWithFormat:@"HID changed · down +%u up +%u",unsigned(a[0]-b[0]),unsigned(a[1]-b[1])];
        } else failure=@"Action deadline expired";
        return false;
    }
public:
    NSString *reason() const {return failure;}
    Attempt(Target t,Activity a,double time,NSString *reviewed):
        target(t),baseline(a),prepared(time),line([reviewed copy]) {}
    void cancel() noexcept { phase.exchange(stopped); }
    // Port owns a prebuilt nonthrowing pair. No suspension between down and up.
    template<class Port,class Read> Result issue(bool confirmed,Port &port,Read read) {
        return issue(confirmed,port,read,[]{return true;});
    }
    template<class Port,class Read,class Live> Result issue(bool confirmed,Port &port,Read read,Live live) {
        Phase expected=fresh;
        if(!phase.compare_exchange_strong(expected,checking)) return Result::consumed;
        if(!confirmed || !target.valid() || !allowed(line) ||
           !check(port.status(target),prepared) || !port.prepare(line) ||
           phase.load()!=checking || !target.matches(read(@""))) return Result::refused;
        auto last=port.status(target);
        if(!check(last,prepared) || !live()) return Result::refused;
        expected=checking;
        if(!phase.compare_exchange_strong(expected,committed)) return Result::refused;
        issued=last.now;
        port.down(target.pid);
        port.up(target.pid); // unconditional, including Stop after commit; original PID only
        if(phase.load()!=committed) return Result::uncertain;
        pending=true;
        return Result::awaitingReadback;
    }
    template<class Port,class Read> Result verify(Port &port,Read exactReadback) {
        if(!pending) return Result::consumed;
        pending=false;
        Phase expected=committed;
        if(phase.load()!=committed || !check(port.status(target),issued) ||
           !target.matches(exactReadback(line)) || !check(port.status(target),issued) ||
           !phase.compare_exchange_strong(expected,complete)) return Result::uncertain;
        return Result::verified;
    }
};

class MacPair {
    CGEventRef press=nullptr, release=nullptr;
    static bool focused(AXUIElementRef owner,CFStringRef key,id wanted) {
        CFTypeRef v=nullptr;
        AXError e=AXUIElementCopyAttributeValue(owner,key,&v);
        bool ok=e==kAXErrorSuccess && v && CFGetTypeID(v)==AXUIElementGetTypeID() &&
            CFEqual(v,(__bridge CFTypeRef)wanted);
        if(v) CFRelease(v);
        return ok;
    }
public:
    MacPair()=default;
    MacPair(const MacPair&)=delete;
    MacPair& operator=(const MacPair&)=delete;
    ~MacPair(){ if(press) CFRelease(press); if(release) CFRelease(release); }
    static Activity sample() {
        Activity a; size_t i=0;
        for(auto type:{kCGEventKeyDown,kCGEventKeyUp,kCGEventFlagsChanged,kCGEventScrollWheel,
            kCGEventLeftMouseDown,kCGEventRightMouseDown,kCGEventOtherMouseDown,
            kCGEventLeftMouseDragged,kCGEventRightMouseDragged,kCGEventOtherMouseDragged,kCGEventLeftMouseUp})
            a.counts[i++]=CGEventSourceCounterForEventType(kCGEventSourceStateHIDSystemState,type);
        return a;
    }
    Status status(const Target &t) const { return probe(t,nil); }
    // Pointer only: keep the keyboard's immutable TextEdit restriction above.
    static Status probe(const Target &t,NSRunningApplication *selected) {
        Status s;
        if(!t.valid() || t.pid==getpid() || !AXIsProcessTrusted() || !CGPreflightPostEventAccess() ||
           IsSecureEventInputEnabled()) return s;
        AXUIElementRef app=AXUIElementCreateApplication(t.pid);
        AXUIElementRef system=AXUIElementCreateSystemWide();
        if(app && system) {
            s.focus=AXUIElementSetMessagingTimeout(app,0.25f)==kAXErrorSuccess &&
                focused(app,kAXFocusedWindowAttribute,t.axWindow) &&
                focused(app,kAXFocusedUIElementAttribute,t.field) &&
                focused(system,kAXFocusedUIElementAttribute,t.field);
        }
        if(app) CFRelease(app);
        if(system) CFRelease(system);
        NSRunningApplication *a=NSWorkspace.sharedWorkspace.frontmostApplication;
        s.front=a.active && !a.terminated && a.processIdentifier==t.pid &&
            (selected ? (!selected.terminated && [selected isEqual:a]) :
            ([a.bundleIdentifier isEqual:@"com.apple.TextEdit"] &&
            [a.executableURL.path isEqual:@"/System/Applications/TextEdit.app/Contents/MacOS/TextEdit"]));
        s.trusted=AXIsProcessTrusted(); s.post=CGPreflightPostEventAccess();
        s.secure=IsSecureEventInputEnabled();
        s.modifiers=(CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState) &
            (kCGEventFlagMaskCommand|kCGEventFlagMaskControl|kCGEventFlagMaskAlternate|
             kCGEventFlagMaskShift|kCGEventFlagMaskSecondaryFn|kCGEventFlagMaskAlphaShift))!=0;
        s.activity=sample(); s.now=NSProcessInfo.processInfo.systemUptime;
        return s;
    }
private:
    friend class Attempt;
    bool prepare(NSString *text) {
        if(press || release || !allowed(text)) return false;
        press=CGEventCreateKeyboardEvent(nullptr,0,true);
        release=CGEventCreateKeyboardEvent(nullptr,0,false);
        if(!press || !release) return false;
        UniChar data[20]; [text getCharacters:data range:NSMakeRange(0,text.length)];
        for(auto event:{press,release}) {
            CGEventSetFlags(event,0);
            CGEventKeyboardSetUnicodeString(event,text.length,data);
            UniChar check[20]; UniCharCount n=0;
            CGEventKeyboardGetUnicodeString(event,20,&n,check);
            if(n!=text.length || memcmp(data,check,n*sizeof(UniChar))) return false;
        }
        return true;
    }
    void down(pid_t pid) noexcept { CGEventPostToPid(pid,press); }
    void up(pid_t pid) noexcept { CGEventPostToPid(pid,release); }
};
}
