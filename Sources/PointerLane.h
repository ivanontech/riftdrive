#pragma once
#import "ForegroundKeys.h"
namespace cfpoint {
using cfkeys::Target;
enum class Kind { off, move, left };
struct Gesture {
    bool sameControl=false,inside=false,leftUp=false;
    NSInteger clicks=0;
    double age=-1;
    bool ok() const {return sameControl && inside && leftUp && clicks==1 && age>=0 && age<0.5;}
};
inline bool activation(NSButton *b,NSWindow *w,NSEvent *e) {
    if(!b || !w || !e || !b.enabled || b.hiddenOrHasHiddenAncestor || e.type!=NSEventTypeLeftMouseUp) return false;
    return Gesture{bool(b.window==w && e.window==w),bool(NSPointInRect([b convertPoint:e.locationInWindow fromView:nil],b.bounds)),
        true,e.clickCount,NSProcessInfo.processInfo.systemUptime-e.timestamp}.ok();
}
struct Review {
    Kind kind=Kind::off;
    Target target;
    CGRect region=CGRectZero; // reviewed safe interior in Quartz global points
    CGPoint point=CGPointZero;
    uint64_t generation=0;
    double at=0;
    bool valid() const {
        return (kind==Kind::move || kind==Kind::left) && target.valid() && generation && at>0 &&
            std::isfinite(region.origin.x) && std::isfinite(region.origin.y) &&
            std::isfinite(region.size.width) && std::isfinite(region.size.height) &&
            region.size.width>8 && region.size.height>8 && std::isfinite(point.x) && std::isfinite(point.y) &&
            std::abs(point.x)<100000 && std::abs(point.y)<100000 &&
            CGRectContainsPoint(CGRectInset(region,4,4),point);
    }
    bool matches(const Review &s) const {
        return valid() && s.valid() && generation==s.generation && kind==s.kind && target.matches(s.target) &&
            CGRectEqualToRect(region,s.region) && CGPointEqualToPoint(point,s.point);
    }
};
struct Baseline { cfkeys::Activity activity; uint32_t moves=0; };
enum class Outcome { refused, consumed, inspect };
class Action {
    const Review pin;
    enum Phase { fresh, checking, committed, stopped };
    std::atomic<Phase> phase{fresh};
public:
    explicit Action(Review r):pin(r){}
    void cancel() noexcept {phase.exchange(stopped);}
    // One call only. A true activation means a second, explicit local confirmation.
    template<class Port,class Read,class Live>
    Outcome issue(bool active,Baseline baseline,Port &p,Read read,Live live) {
        Phase expected=fresh;
        if(!phase.compare_exchange_strong(expected,checking)) return Outcome::consumed;
        if(!active || !pin.valid() || !live() || !p.ready(pin,baseline) || !p.prepare(pin) ||
           phase.load()!=checking || !pin.matches(read()) || !p.hit(pin) ||
           !p.ready(pin,baseline) || !live()) return Outcome::refused;
        expected=checking;
        if(!phase.compare_exchange_strong(expected,committed)) return Outcome::refused;
        if(pin.kind==Kind::move) p.move();
        else { p.down(pin.target.pid); p.up(pin.target.pid); }
        return Outcome::inspect; // Quartz has no delivery receipt; never auto-repeat.
    }
};
class Quartz {
    friend class Action;
    NSRunningApplication *app;
    CGEventRef first=nullptr,second=nullptr;
    bool ready(const Review &r,Baseline b) const {
        if(!app || app.terminated || app.processIdentifier!=r.target.pid) return false;
        auto s=cfkeys::MacPair::probe(r.target,app);
        if(!s.ready(b.activity,r.at) || sample().moves!=b.moves) return false;
        for(unsigned i=0;i<32;i++) if(CGEventSourceButtonState(kCGEventSourceStateCombinedSessionState,(CGMouseButton)i)) return false;
        return true;
    }
    static bool hit(const Review &r) {
        AXUIElementRef sys=AXUIElementCreateSystemWide(),el=nullptr;
        if(!sys) return false;
        auto error=AXUIElementCopyElementAtPosition(sys,r.point.x,r.point.y,&el);
        CFRelease(sys);
        if(!el) return false;
        pid_t pid=0;
        bool ok=error==kAXErrorSuccess && AXUIElementGetPid(el,&pid)==kAXErrorSuccess && pid==r.target.pid &&
            CFEqual(el,(__bridge CFTypeRef)r.target.field);
        CFTypeRef role=nullptr,window=nullptr;
        ok=ok && AXUIElementCopyAttributeValue(el,kAXWindowAttribute,&window)==kAXErrorSuccess && window &&
            CFEqual(window,(__bridge CFTypeRef)r.target.axWindow) &&
            AXUIElementCopyAttributeValue(el,kAXRoleAttribute,&role)==kAXErrorSuccess && role &&
            (CFEqual(role,kAXTextAreaRole) || CFEqual(role,kAXGroupRole));
        if(window) CFRelease(window);
        if(role) CFRelease(role);
        CFRelease(el); return ok;
    }
    bool prepare(const Review &r) {
        if(first || second) return false;
        bool click=r.kind==Kind::left;
        first=CGEventCreateMouseEvent(nullptr,click?kCGEventLeftMouseDown:kCGEventMouseMoved,r.point,kCGMouseButtonLeft);
        if(click) second=CGEventCreateMouseEvent(nullptr,kCGEventLeftMouseUp,r.point,kCGMouseButtonLeft);
        if(!first || (click && !second)) return false;
        for(auto e:{first,second}) if(e) {
            CGEventSetFlags(e,0);
            if(click) CGEventSetIntegerValueField(e,kCGMouseEventClickState,1);
        }
        return true;
    }
    void move() noexcept {CGEventPost(kCGSessionEventTap,first);}
    void down(pid_t pid) noexcept {CGEventPostToPid(pid,first);}
    void up(pid_t pid) noexcept {CGEventPostToPid(pid,second);}
public:
    explicit Quartz(NSRunningApplication *selected):app(selected){}
    Quartz(const Quartz&)=delete;
    Quartz& operator=(const Quartz&)=delete;
    ~Quartz(){if(first) CFRelease(first); if(second) CFRelease(second);}
    static Baseline sample(){return {cfkeys::MacPair::sample(),CGEventSourceCounterForEventType(kCGEventSourceStateHIDSystemState,kCGEventMouseMoved)};}
};
}
