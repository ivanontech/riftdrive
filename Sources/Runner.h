#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <spawn.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>
#include <atomic>
#include <vector>
#include <mutex>
#include <sys/stat.h>
static double clockSeconds(){return NSProcessInfo.processInfo.systemUptime;}
static bool slow(double elapsed){return elapsed>=6;}
static NSDictionary *object(NSData *data){
    if(!data.length || data.length>262144)return nil;
    id d=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [d isKindOfClass:NSDictionary.class]?d:nil;
}
// nil means a personal Claude subscription login and nothing contradicting it.
// Field names may be shown; values such as email or organization never are.
static NSString *authIssue(NSDictionary *d){
    if(![d isKindOfClass:NSDictionary.class])return @"Claude Code gave no readable sign-in status.";
    // New harmless fields appear between versions, so unknown names are ignored unless they are about money and switched on.
    for(id k in d)if([k isKindOfClass:NSString.class] && d[k]==(__bridge id)kCFBooleanTrue &&
        [k rangeOfString:@"overage|extraUsage|credit|payAsYouGo" options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location!=NSNotFound)return [NSString stringWithFormat:@"Claude Code reports that paid extra usage may be on (%@).",k];
    if(d[@"loggedIn"]!=(__bridge id)kCFBooleanTrue)return @"Claude Code is not signed in.";
    if(![d[@"authMethod"] isEqual:@"claude.ai"])return @"Claude Code is using an API key, token or other provider, not a Claude subscription. That could bill separately.";
    if(![d[@"apiProvider"] isEqual:@"firstParty"])return @"Claude Code is not connected directly to Anthropic.";
    for(NSString *k in @[@"apiKeySource",@"tokenSource",@"billingSource",@"apiKeyHelper",@"gateway",@"profile"]){
        id v=d[k]; if(v && v!=NSNull.null && ![v isEqual:@"none"])return [NSString stringWithFormat:@"Claude Code reports another credential or billing source (%@).",k];
    }
    for(NSString *k in @[@"extraUsageEnabled",@"usageCreditsEnabled",@"isUsingOverage"])if(d[k] && d[k]!=(__bridge id)kCFBooleanFalse)return @"Claude Code reports that paid extra usage may be on.";
    id p=d[@"subscriptionType"];
    if([p isEqual:@"pro"]||[p isEqual:@"max"]||[p isEqual:@"ultra"])return nil;
    return @"This prototype accepts only personal Pro, Max or Ultra plans. Claude Code did not report one.";
}
[[maybe_unused]] static bool subscription(NSDictionary *d){return !authIssue(d);}
static NSString *answerText(NSDictionary *d){
    if(![d[@"type"] isEqual:@"result"] || ![d[@"subtype"] isEqual:@"success"] || d[@"is_error"]!=(__bridge id)kCFBooleanFalse || ![d[@"result"] isKindOfClass:NSString.class])return nil;
    if(d[@"permission_denials"] && ![d[@"permission_denials"] isEqual:@[]])return nil;
    NSString *v=[d[@"result"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];return v.length?v:nil;
}
// The models that really answered, most output first, exactly as Claude Code names them. nil when it does not say.
[[maybe_unused]] static NSString *modelNames(NSDictionary *d){
    NSDictionary *u=d[@"modelUsage"];if(![u isKindOfClass:NSDictionary.class] || !u.count)return nil;
    NSArray *k=[u.allKeys sortedArrayUsingComparator:^NSComparisonResult(id a,id b){
        auto n=^double(id x){id v=[u[x] isKindOfClass:NSDictionary.class]?u[x][@"outputTokens"]:nil;return [v isKindOfClass:NSNumber.class]?[v doubleValue]:0;};
        return n(a)>n(b)?NSOrderedAscending:n(a)<n(b)?NSOrderedDescending:NSOrderedSame;}];
    return [k componentsJoinedByString:@" + "];
}
// The status check only reads the saved sign-in. It can say "signed in" while the service no longer accepts it.
[[maybe_unused]] static bool needsLogin(NSDictionary *d){
    NSString *r=[d[@"result"] isKindOfClass:NSString.class]?d[@"result"]:@"";
    if([d[@"api_error_status"] isKindOfClass:NSNumber.class] && [d[@"api_error_status"] integerValue]==401)return true;
    return [r rangeOfString:@"/login|login (expired|reached)|not logged in|oauth token|invalid authentication|failed to authenticate" options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location!=NSNotFound;
}
// Refused before any answer was made, so asking again by hand cannot do anything twice.
[[maybe_unused]] static bool notTaken(NSDictionary *d){
    NSInteger http=[d[@"api_error_status"] isKindOfClass:NSNumber.class]?[d[@"api_error_status"] integerValue]:0;
    return d[@"is_error"]==(__bridge id)kCFBooleanTrue && (needsLogin(d) || (http>=400 && http<500));
}
// For the diagnostics log: codes and field names only, never the text.
[[maybe_unused]] static NSString *trace(NSDictionary *d,int code){
    auto word=^NSString *(NSString *k){id v=d[k];if([v isKindOfClass:NSNumber.class])return [v stringValue];return [v isKindOfClass:NSString.class] && [v rangeOfString:@"^[a-z_]{1,40}$" options:NSRegularExpressionSearch].location==0?v:@"-";};
    return [NSString stringWithFormat:@"exit %d, http %@, ended %@, sign-in refused %@",code,word(@"api_error_status"),word(@"terminal_reason"),needsLogin(d)?@"yes":@"no"];
}
// Why Claude Code gave no answer, in its own words sorted into fixed ones. It exits with 1 and still prints a result
// whose is_error is true and whose "result" holds the reason; that reason used to be thrown away.
[[maybe_unused]] static NSString *refusal(NSDictionary *d){
    NSString *r=[d[@"result"] isKindOfClass:NSString.class]?d[@"result"]:@"";
    auto has=^bool(NSString *p){return [r rangeOfString:p options:NSRegularExpressionSearch|NSCaseInsensitiveSearch].location!=NSNotFound;};
    NSString *when=@"";NSRange w=[r rangeOfString:@"resets? [A-Za-z0-9:, ()/_+-]{2,48}" options:NSRegularExpressionSearch|NSCaseInsensitiveSearch];
    if(w.location!=NSNotFound)when=[NSString stringWithFormat:@" It %@.",[r substringWithRange:w]];
    NSInteger http=[d[@"api_error_status"] isKindOfClass:NSNumber.class]?[d[@"api_error_status"] integerValue]:0;
    for(NSArray *p in @[@[@"weekly limit",@"weekly"],@[@"session limit|5-hour limit",@"session"],@[@"opus limit",@"Opus"],@[@"sonnet limit",@"Sonnet"]])
        if(has(p[0]))return [NSString stringWithFormat:@"Your Claude plan's %@ limit is reached.%@",p[1],when];
    if(has(@"spend limit|spending limit"))return @"Claude Code reports that a spend limit is reached. Check /usage in Claude Code.";
    if(has(@"usage credits|credit balance|extra usage"))return @"Claude Code says this needs paid usage credits. riftdrive did not buy or turn on anything.";
    if(has(@"hit your .{0,40}limit|usage limit"))return [@"A Claude usage limit is reached." stringByAppendingString:when];
    if(needsLogin(d))return @"Claude did not accept Claude Code's saved sign-in. Press Sign in… to renew it. Your request was not answered.";
    if(http==403)return @"Anthropic refused this request (code 403). That can be the network, a VPN, the region or the account. Try the same question in Claude Code itself.";
    if(http==429 || has(@"temporarily limiting|rate.?limit|rejected .429"))return @"Claude is limiting requests for a moment. Try again shortly.";
    if(http>=500 || has(@"overloaded|internal server"))return @"Claude's service has a problem right now. Try again shortly.";
    if(has(@"connection error|unable to connect|connection (refused|reset|closed)|timed? ?out|network|ENOTFOUND|ECONN"))return @"Claude Code could not reach Anthropic. Check the internet connection.";
    if(has(@"too long|context limit"))return @"That was too much text for one request. Start a new task.";
    if(http==404 || has(@"selected model|model .{0,60}(not|unavailable|access)"))return @"Claude Code could not use the chosen model. Pick another under Claude.";
    if(http)return [NSString stringWithFormat:@"Claude refused the request (code %ld).",(long)http];
    return nil;
}
[[maybe_unused]] static NSString *planName(NSDictionary *d){id p=d[@"subscriptionType"];return [p isKindOfClass:NSString.class]?[p capitalizedString]:@"";}
// The official client owns the whole sign-in, including the browser and every method it offers.
[[maybe_unused]] static NSArray *loginArguments(){return @[@"auth",@"login"];}
static NSArray *arguments(bool check,NSString *system=@"",NSString *model=nil){
    if(check)return @[@"auth",@"status"];
    NSArray *extra=model.length?@[@"--model",model]:@[];
    return [extra arrayByAddingObjectsFromArray:@[@"--system-prompt",system.length?system:@"Answer briefly in plain text.",@"-p",@"--setting-sources",@"project",@"--output-format",@"json",@"--tools",@"",@"--disallowedTools",@"*",@"--strict-mcp-config",@"--disable-slash-commands",@"--no-chrome",@"--permission-mode",@"dontAsk",@"--no-session-persistence",@"--max-turns",@"1"]];
}
/// The same client and limits, but it waits for one message instead of getting it at the start. It answers that one and ends.
[[maybe_unused]] static NSArray *waitingArguments(NSString *system,NSString *model){
    NSMutableArray *a=[arguments(false,system,model) mutableCopy];NSUInteger i=[a indexOfObject:@"--output-format"];
    a[i+1]=@"stream-json";[a addObjectsFromArray:@[@"--input-format",@"stream-json",@"--verbose"]];return a;
}
[[maybe_unused]] static NSData *message(NSData *prompt){
    NSString *s=[[NSString alloc] initWithData:prompt encoding:NSUTF8StringEncoding];if(!s)return nil;
    NSMutableData *d=[[NSJSONSerialization dataWithJSONObject:@{@"type":@"user",@"message":@{@"role":@"user",@"content":@[@{@"type":@"text",@"text":s}]}} options:0 error:nil] mutableCopy];
    [d appendBytes:"\n" length:1];return d;
}
/// The one result line among the others. Two of them would be a protocol nobody checked, so that is no answer.
[[maybe_unused]] static NSData *resultLine(NSData *out){
    NSData *hit=nil;const char *b=(const char *)out.bytes;NSUInteger from=0;
    for(NSUInteger i=0;i<=out.length;i++)if(i==out.length || b[i]=='\n'){
        NSData *l=[out subdataWithRange:NSMakeRange(from,i-from)];from=i+1;
        if([object(l)[@"type"] isEqual:@"result"]){if(hit)return nil;hit=l;}
    }
    return hit;
}
static NSArray *environment(){
#ifdef FIXTURE_ONLY
    return @[@"HOME=/var/empty",@"PATH=/usr/bin:/bin"];
#else
    // Without USER the official client cannot find its own saved login and reports "signed out".
    return @[[ @"HOME=" stringByAppendingString:NSHomeDirectory()],[@"USER=" stringByAppendingString:NSUserName()],[@"LOGNAME=" stringByAppendingString:NSUserName()],[@"TMPDIR=" stringByAppendingString:NSTemporaryDirectory()],@"PATH=/usr/bin:/bin:/usr/sbin:/sbin",@"LANG=en_US.UTF-8",@"CLAUDE_CODE_DISABLE_ARTIFACT=1",@"CLAUDE_CODE_SAFE_MODE=1",@"CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1",@"DISABLE_AUTOUPDATER=1"];
#endif
}
static bool verified(NSString *path,pid_t pid){
    SecRequirementRef req=nullptr;
    if(SecRequirementCreateWithString(CFSTR("anchor apple generic and identifier \"com.anthropic.claude-code\" and certificate leaf[subject.OU] = \"Q6L2SF6YDW\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"),0,&req))return false;
    bool ok=false;
    if(!pid){
        SecStaticCodeRef code=nullptr;
        if(!SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:path],0,&code)){
            ok=SecStaticCodeCheckValidity(code,kSecCSStrictValidate|kSecCSCheckAllArchitectures,req)==0; CFRelease(code);
        }
    }else{
        SecCodeRef code=nullptr;NSDictionary *attributes=@{(__bridge NSString *)kSecGuestAttributePid:@(pid)};
        if(!SecCodeCopyGuestWithAttributes(nullptr,(__bridge CFDictionaryRef)attributes,0,&code)){
            ok=SecCodeCheckValidity(code,0,req)==0;CFRelease(code);
        }
    }
    CFRelease(req);return ok;
}
// The full file check reads the whole client, so repeat it only when the file changes. The running
// process is checked every time, before it is allowed to continue.
[[maybe_unused]] static bool fileVerified(NSString *path){
    static std::mutex guard;static NSString *known=nil;
    struct stat s={};if(stat(path.fileSystemRepresentation,&s))return false;
    NSString *key=[NSString stringWithFormat:@"%@|%llu|%llu|%lld|%ld.%ld|%ld.%ld",path,(unsigned long long)s.st_dev,(unsigned long long)s.st_ino,(long long)s.st_size,s.st_mtimespec.tv_sec,s.st_mtimespec.tv_nsec,s.st_ctimespec.tv_sec,s.st_ctimespec.tv_nsec];
    std::lock_guard<std::mutex> hold(guard);
    if([known isEqual:key])return true;
    if(!verified(path,0))return false;
    known=key;return true;
}
static constexpr NSUInteger maxPrompt=240000;
struct Child {
    std::mutex lock;pid_t pid=0;std::atomic<bool> stopped{false};
    void stop(){stopped=true;std::lock_guard<std::mutex> guard(lock);if(pid>0){kill(-pid,SIGKILL);kill(pid,SIGKILL);}}
    bool current(NSUInteger generation,NSUInteger expected){return !stopped && generation==expected;}
    int idleIn=-1,idleOut=-1;   // a child started ahead of time: its two pipes
    ~Child(){drop();}
    /// Ends a waiting child and collects it.
    void drop(){
        stopped=true;std::lock_guard<std::mutex> guard(lock);if(idleIn<0 && idleOut<0)return;
        if(pid>0){kill(-pid,SIGKILL);kill(pid,SIGKILL);int s;pid_t x;do{x=waitpid(pid,&s,0);}while(x<0 && errno==EINTR);pid=0;}
        if(idleIn>=0)close(idleIn);if(idleOut>=0)close(idleOut);idleIn=idleOut=-1;
    }
    /// Starts and checks the client, and leaves it waiting. Nothing is given to it.
    bool prepare(NSString *path,NSArray *args){
        NSString *why=nil;int in=-1,out=-1;pid_t p=0;if(!begin(path,args,&why,in,out,p))return false;
        {std::lock_guard<std::mutex> guard(lock);idleIn=in;idleOut=out;}
        if(stopped){drop();return false;}
        return true;
    }
    bool waiting(){
        std::lock_guard<std::mutex> guard(lock);siginfo_t i={};
        return !stopped && idleIn>=0 && pid>0 && waitid(P_PID,pid,&i,WEXITED|WNOHANG|WNOWAIT)==0 && i.si_pid==0;
    }
    /// Gives the waiting child its one message.
    NSData *use(NSData *input,double seconds,NSString **why,bool *launched,int *code){
        int in,out;pid_t p;{std::lock_guard<std::mutex> guard(lock);in=idleIn;out=idleOut;p=pid;idleIn=idleOut=-1;}
        *why=@"Claude Code could not be started.";if(in<0 || p<=0)return nil;
        if(!stopped && launched)*launched=true;
        return talk(in,out,p,input,seconds,why,code,false);
    }
    // launched: set once the child is allowed to run, so a prompt may have left this Mac.
    // code: when given, a nonzero exit still returns the output. hold: keep stdin open (sign-in).
    NSData *run(NSString *path,NSArray *args,NSData *input,double seconds,NSString **why,bool *launched=nullptr,int *code=nullptr,bool hold=false){
        *why=@"Claude Code could not be started.";
        if(stopped || input.length>maxPrompt)return nil;
        int in=-1,out=-1;pid_t p=0;if(!begin(path,args,why,in,out,p))return nil;
        if(!stopped && launched)*launched=true;
        return talk(in,out,p,input,seconds,why,code,hold);
    }
    // Starts the client, stopped at first, checks its signature and lets it run. true: there is a child to collect, also when it was refused.
    bool begin(NSString *path,NSArray *args,NSString **why,int &feed,int &answer,pid_t &child){
#ifndef FIXTURE_ONLY
        if(!fileVerified(path)){*why=@"Claude Code changed; press Connect again";return false;}
#endif
        int in[2],out[2];if(pipe(in))return false;if(pipe(out)){close(in[0]);close(in[1]);return false;}
        for(int d:{in[0],in[1],out[0],out[1]})fcntl(d,F_SETFD,FD_CLOEXEC);
        // The prompt goes through this pipe only; no shell, argument or file. It is fed below as the client reads.
        bool ready=fcntl(in[1],F_SETNOSIGPIPE,1)==0 && fcntl(in[1],F_SETFL,O_NONBLOCK)==0;
        auto release=[&]{if(in[1]>=0)close(in[1]);in[1]=-1;};
        posix_spawn_file_actions_t f;posix_spawnattr_t a;
        if(posix_spawn_file_actions_init(&f)){release();close(in[0]);close(out[0]);close(out[1]);return false;}
        if(posix_spawnattr_init(&a)){release();posix_spawn_file_actions_destroy(&f);close(in[0]);close(out[0]);close(out[1]);return false;}
        ready=ready && !posix_spawn_file_actions_addchdir(&f,"/var/empty") && !posix_spawn_file_actions_adddup2(&f,in[0],0) && !posix_spawn_file_actions_adddup2(&f,out[1],1) && !posix_spawn_file_actions_addopen(&f,2,"/dev/null",O_WRONLY,0) && !posix_spawnattr_setflags(&a,POSIX_SPAWN_CLOEXEC_DEFAULT|POSIX_SPAWN_SETPGROUP|POSIX_SPAWN_START_SUSPENDED) && !posix_spawnattr_setpgroup(&a,0) && fcntl(out[0],F_SETFL,O_NONBLOCK)==0;
        NSArray *env=environment(); std::vector<char*> av,ev;
        av.push_back((char *)path.fileSystemRepresentation);for(NSString *s in args)av.push_back((char *)s.UTF8String);av.push_back(nullptr);
        for(NSString *s in env)ev.push_back((char *)s.UTF8String);ev.push_back(nullptr);
        pid_t p=0;{
            std::lock_guard<std::mutex> guard(lock);
            if(ready && !stopped && posix_spawn(&p,av[0],&f,&a,av.data(),ev.data())==0)pid=p;else p=0;
        }
        posix_spawnattr_destroy(&a);posix_spawn_file_actions_destroy(&f);close(in[0]);close(out[1]);if(!p){release();close(out[0]);return false;}
#ifndef FIXTURE_ONLY
        bool trusted=verified(path,p);
#else
        bool trusted=[path isEqual:NSBundle.mainBundle.executablePath];
#endif
        if(!trusted){*why=@"Child signature not verified · refused";stop();}
        if(!stopped)kill(p,SIGCONT);
        feed=in[1];answer=out[0];child=p;return true;
    }
    // Feeds the prompt, reads the answer and collects the child.
    NSData *talk(int feed,int answer,pid_t p,NSData *input,double seconds,NSString **why,int *code,bool hold){
        int in[2]={-1,feed},out[2]={answer,-1};NSUInteger fed=0;auto release=[&]{if(in[1]>=0)close(in[1]);in[1]=-1;};
        double end=clockSeconds()+seconds;NSMutableData *buf=[NSMutableData data];int status=0;bool exited=false,done=false;
        while(!done || !exited){
            if(in[1]>=0 && !hold && !stopped){
                ssize_t w=fed<input.length?write(in[1],(const char *)input.bytes+fed,input.length-fed):0;
                if(w>0)fed+=w;
                if(fed>=input.length || (w<0 && errno!=EAGAIN && errno!=EINTR)){close(in[1]);in[1]=-1;}
            }
            char chunk[8192];ssize_t n=read(out[0],chunk,sizeof chunk);
            if(n>0){if(buf.length+n>262144){*why=@"Output too large · stopped";stop();}else [buf appendBytes:chunk length:n];}
            else if(!n)done=true;
            else if(errno!=EINTR && errno!=EAGAIN){*why=@"Output unavailable";stop();done=true;}
            if(!exited){
                std::lock_guard<std::mutex> guard(lock);
                siginfo_t info={};
                // Keep the leader unreaped until group cleanup to avoid signalling a reused PID.
                if(waitid(P_PID,p,&info,WEXITED|WNOHANG|WNOWAIT)==0){
                    if(info.si_pid==p){kill(-p,SIGKILL);pid_t x;do{x=waitpid(p,&status,0);}while(x<0&&errno==EINTR);pid=0;exited=true;if(x!=p)stopped=true;}
                }else if(errno!=EINTR){pid=0;exited=true;stopped=true;}
            }
            if(clockSeconds()>end && !stopped){*why=input.length?@"Timed out and stopped. It may still count toward usage.":@"Claude Code took too long and was stopped. No question was sent.";stop();}
            if(stopped && exited)break;
            if(n<=0)usleep(10000);
        }
        close(out[0]);release(); if(stopped)return nil;
        if(code && WIFEXITED(status)){*code=WEXITSTATUS(status);return buf;}
        if(!WIFEXITED(status)||WEXITSTATUS(status)!=0){*why=input.length?@"Claude Code failed. Check limits with /usage in Claude Code. Not retried.":@"Subscription check failed · open Claude Code separately: /login, /status, /usage. No prompt sent.";return nil;}
        return buf;
    }
};
