#import "Bridge.h"
#import "Runner.h"
#import "Discovery.h"
#include <memory>
#ifdef FIXTURE_ONLY
#error Never compile the app with a fixture client
#endif
static NSString *const checkUsage=@"riftdrive cannot see your remaining usage or whether paid extra usage is on. Check /usage in Claude Code.";
@implementation SubscriptionClient {
    std::shared_ptr<Child> active,idle;NSString *idleKey;BOOL idleReady;   // idle: started ahead of time, has been given nothing
    NSUInteger generation; NSString *selected,*manual; BOOL signedIn; double checkedAt;
}
+ (BOOL)isSlow:(double)elapsed {return slow(elapsed);}
- (BOOL)connected {return selected && signedIn;}
- (BOOL)busy {return active!=nullptr;}
// STOP: ends the running child. The connection survives; every send checks it again.
- (void)cancel {++generation;if(active)active->stop();active.reset();[self dropIdle];}
- (void)dropIdle {auto w=idle;idle.reset();idleKey=nil;idleReady=NO;if(w)dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{w->drop();});}
static NSString *warmKey(NSString *path,NSString *system,NSString *model){return [@[path,model?:@"",system] componentsJoinedByString:@"\n"];}
static constexpr double idleFor=300;
- (void)prepare:(NSString *)system model:(NSString *)model {
    if(!self.connected || active || clockSeconds()-checkedAt>300)return;   // when the sign-in is due for a check, that goes first
    NSString *path=selected,*key=warmKey(path,system,model);if(idle && [idleKey isEqual:key])return;
    [self dropIdle];auto w=std::make_shared<Child>();idle=w;idleKey=key;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{@autoreleasepool{
        bool ok=w->prepare(path,waitingArguments(system,model));
        dispatch_async(dispatch_get_main_queue(),^{if(self->idle!=w)return;if(ok)self->idleReady=YES;else [self dropIdle];});
    }});
    __weak SubscriptionClient *me=self;std::weak_ptr<Child> then=w;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(idleFor*NSEC_PER_SEC)),dispatch_get_main_queue(),^{SubscriptionClient *s=me;auto x=then.lock();if(s && x && s->idle==x)[s dropIdle];});
}
// Forgets the client here. It does not sign out of Claude Code.
- (void)disconnect {[self cancel];selected=nil;manual=nil;signedIn=NO;}
- (void)connect:(NSString *)choice signIn:(BOOL)signIn completion:(void (^)(ConnectState,NSString *))completion {
    if(active){completion(ConnectBlocked,@"Busy. Press STOP first.");return;}
    [self disconnect];manual=[choice copy];
    auto op=std::make_shared<Child>();active=op;NSUInteger stamp=++generation;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{@autoreleasepool{
        NSString *why=nil,*path=locateClient(choice,&why);ConnectState state=ConnectMissing;
        if(path && signIn){
            int code=-1;(void)op->run(path,loginArguments(),nil,300,&why,nullptr,&code,true);
            if(code!=0){state=ConnectSignedOut;why=@"Sign-in did not finish. You can also open Terminal, run claude, use /login, then press Connect again.";}
        }
        if(path && !op->stopped && state!=ConnectSignedOut){
            int code=-1;NSDictionary *d=object(op->run(path,arguments(true),nil,15,&why,nullptr,&code));
            NSString *issue=authIssue(d);
            if(!issue && code==0){state=ConnectReady;why=[NSString stringWithFormat:@"Connected to your Claude %@ subscription through your own Claude Code sign-in. No API key is used.\n%@",planName(d),checkUsage];}
            else if(d && d[@"loggedIn"]==(__bridge id)kCFBooleanFalse){state=ConnectSignedOut;why=@"Claude Code says it is not signed in. Press Sign in. Claude Code opens your browser and handles it; riftdrive never sees your password or token.";}
            else{state=ConnectBlocked;if(d || code>=0)why=[(issue?:@"Claude Code status check failed.") stringByAppendingString:@"\nNothing was sent."];}
        }
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->active!=op || stamp!=self->generation)return;
            self->active.reset();
            if(path)self->selected=path;
            self->signedIn=state==ConnectReady;if(self->signedIn)self->checkedAt=clockSeconds();
            completion(state,why?:@"Unavailable");
        });
    }});
}
- (void)ask:(NSString *)prompt system:(NSString *)system model:(NSString *)model completion:(void (^)(NSString *,NSString *,BOOL))completion {
    NSData *data=[prompt dataUsingEncoding:NSUTF8StringEncoding];
    if(active || !data.length || data.length>maxPrompt || [prompt hasPrefix:@"/"]){completion(nil,@"Busy, or the request was too long. Nothing was sent.",NO);return;}
    if(!self.connected){completion(nil,@"Not connected. Press Connect.",NO);return;}
    _lastUsage=nil;NSString *expected=selected,*choice=manual;
    // The one that is waiting is used only for exactly the same client, system text and model.
    bool warm=clockSeconds()-checkedAt<=300 && idle && idleReady && [idleKey isEqual:warmKey(selected,system,model)] && idle->waiting();
    _lastWarm=warm;
    std::shared_ptr<Child> ready=warm?idle:nullptr;if(warm){idle.reset();idleKey=nil;idleReady=NO;}else [self dropIdle];
    auto op=warm?ready:std::make_shared<Child>(); active=op;NSUInteger stamp=++generation;
    bool recheck=clockSeconds()-checkedAt>300;   // a task makes many requests; plan and login are rechecked every five minutes
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{@autoreleasepool{
        NSString *why=nil,*text=nil,*named=nil;bool sent=false,lost=false,login=false,checked=!recheck;NSString *seen=nil;NSDictionary *spent=nil;
        NSString *path=expected;
        if(recheck){
            path=locateClient(choice,&why);
            if(path && ![path isEqual:expected]){why=@"Claude Code changed since you connected. Press Connect again.";path=nil;}
        }
        if(!path)lost=true;
        if(path && !op->stopped && recheck){
            int code=-1;NSDictionary *d=object(op->run(path,arguments(true),nil,15,&why,nullptr,&code));
            NSString *issue=authIssue(d);
            if(issue || code!=0){why=[(issue?:@"Claude Code status check failed.") stringByAppendingString:@" Nothing was sent."];lost=true;}
            else checked=true;
        }
        if(path && checked && !op->stopped){
            int code=-1;NSData *response=warm?resultLine(op->use(message(data),120,&why,&sent,&code)):op->run(path,arguments(false,system,model),data,120,&why,&sent,&code);
            if(response){NSDictionary *d=object(response);if(code!=0 || !answerText(d)){seen=trace(d,code);login=needsLogin(d);if(notTaken(d))sent=false;}named=modelNames(d);if(d){NSMutableDictionary *u=[NSMutableDictionary dictionary];for(NSString *k in @[@"usage",@"total_cost_usd"])if(d[k])u[k]=d[k];if(named)u[@"model"]=named;spent=u;}text=code==0?answerText(d):nil;why=text?nil:refusal(d)?:[NSString stringWithFormat:@"Claude Code ended without an answer or a known reason (code %d). That does not mean a limit was reached.",code];}
        }
        dispatch_async(dispatch_get_main_queue(),^{
            if(self->active!=op || stamp!=self->generation)return;
            self->active.reset();if(lost || login)self->signedIn=NO;self->_needsSignIn=login;self->_lastTrace=seen;self->_lastUsage=spent;
            if(recheck && checked)self->checkedAt=clockSeconds();
            if(text)self->_lastModel=named;
            completion(text,why,sent);
        });
    }});
}
@end
