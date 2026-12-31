#import <Cocoa/Cocoa.h>
NS_ASSUME_NONNULL_BEGIN
/// Lists one app's current menu shortcuts. Main thread only. Reads; never presses, prompts, stores or sends.
@interface MenuGuide : NSObject
/// `rows` is display text such as "⌘B   Format › Font › Bold". `problem` may accompany a partial list.
- (void)readApp:(NSRunningApplication *)app completion:(void (^)(NSArray<NSString *> *rows,NSString * _Nullable problem))completion NS_SWIFT_NAME(read(_:completion:));
/// Wire to STOP. A cancelled read never calls back.
- (void)cancel;
@end
NS_ASSUME_NONNULL_END
