#import "MenuGuide.h"
#import "MenuLane.h"
#include <memory>
@implementation MenuGuide {
    std::shared_ptr<std::atomic_bool> token;
    dispatch_queue_t queue;
}
- (void)cancel { if(token) token->store(false); token.reset(); }
- (void)readApp:(NSRunningApplication *)app completion:(void (^)(NSArray<NSString *> *,NSString *))completion {
    [self cancel];
    if(app.terminated) { completion(@[],@"That app has quit"); return; }
    if(!queue) queue=dispatch_queue_create("local.opendive.menus",DISPATCH_QUEUE_SERIAL);
    auto mine=std::make_shared<std::atomic_bool>(true); token=mine;
    pid_t pid=app.processIdentifier;
    dispatch_async(queue,^{
        auto result=cfmenu::scan(pid,[mine]{ return mine->load(); });
        NSMutableArray<NSString *> *rows=[NSMutableArray array];
        for(auto &i:result.items) [rows addObject:[NSString stringWithFormat:@"%@   %@%@%@",i.keys,i.path,i.path.length?@" › ":@"",i.title]];
        NSString *problem=result.problem;
        dispatch_async(dispatch_get_main_queue(),^{
            if(!mine->load()) return;
            mine->store(false);
            if(app.terminated) completion(@[],@"That app has quit");
            else completion(rows,problem?:rows.count?nil:@"No shortcuts found in this app's menus");
        });
    });
}
@end
