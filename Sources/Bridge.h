#import <Foundation/Foundation.h>
#import "MenuGuide.h"
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, ConnectState) { ConnectMissing, ConnectSignedOut, ConnectBlocked, ConnectReady };
@interface SubscriptionClient : NSObject
@property(nonatomic,readonly) BOOL connected;
@property(nonatomic,readonly) BOOL busy;
/// The model named in the newest reply, or nil when none was named.
@property(nonatomic,readonly,nullable) NSString *lastModel;
/// The service refused the saved sign-in, although the local status check still says signed in.
@property(nonatomic,readonly) BOOL needsSignIn;
/// Codes from the newest failure, for the diagnostics log. No text.
@property(nonatomic,readonly,nullable) NSString *lastTrace;
/// Numbers of the newest reply as Claude Code gave them: usage and cost, no text. nil when it gave none.
@property(nonatomic,readonly,nullable) NSDictionary<NSString *,id> *lastUsage;
/// The newest request went to a Claude Code that was already started and waiting.
@property(nonatomic,readonly) BOOL lastWarm;
+ (BOOL)isSlow:(double)elapsed;
- (void)connect:(NSString *)choice signIn:(BOOL)signIn completion:(void (^)(ConnectState, NSString *))completion;
/// One request, one answer, no tools. The last value is YES once it may have left this Mac.
- (void)ask:(NSString *)prompt system:(NSString *)system model:(nullable NSString *)model completion:(void (^)(NSString * _Nullable, NSString * _Nullable, BOOL))completion NS_SWIFT_NAME(ask(_:system:model:completion:));
/// Starts Claude Code ahead of the next request with the same system text and model. Nothing is given to it, and it ends by itself after a while.
- (void)prepare:(NSString *)system model:(nullable NSString *)model NS_SWIFT_NAME(prepare(_:model:));
- (void)cancel;
- (void)disconnect;
@end

typedef NS_ENUM(NSInteger, QueueState) { QueueReview, QueueReady, QueueSending, QueueUncertain };
typedef NS_ENUM(NSInteger, QueueOutcome) { QueueAnswered, QueueNotSent, QueueMaybeSent };
NS_SWIFT_SENDABLE
@interface QueueItem : NSObject
@property(nonatomic,readonly) uint64_t key;
@property(nonatomic,readonly) uint32_t attempt;
@property(nonatomic,readonly) NSString *text;
@property(nonatomic,readonly) QueueState state;
@property(nonatomic,readonly) BOOL voice;
@end
/// Main thread only. Methods returning a string return a problem, or nil on success.
@interface LocalQueue : NSObject
/// How the saved file is encrypted. Set before load. Without it nothing is written.
+ (void)sealWith:(NSData *_Nullable (^)(NSData *data))seal openWith:(NSData *_Nullable (^)(NSData *data))open;
@property(nonatomic,readonly) NSArray<QueueItem *> *items;
@property(nonatomic,readonly) BOOL paused;
@property(nonatomic,readonly) BOOL kept;
@property(nonatomic,readonly,nullable) NSString *fault;
- (void)load;
- (nullable NSString *)add:(NSString *)text voice:(BOOL)voice approve:(BOOL)approve;
- (nullable NSString *)edit:(uint64_t)key text:(NSString *)text;
- (nullable NSString *)approve:(uint64_t)key;
- (nullable NSString *)discard:(uint64_t)key;
- (nullable NSString *)clear;
- (nullable NSString *)keep:(BOOL)on NS_SWIFT_NAME(keep(_:));
- (void)hold:(NSString *)reason;
- (void)resume;
/// Earlier questions that never left this Mac go back to review. Returns how many.
- (NSInteger)setAside;
- (nullable QueueItem *)claimOnline:(BOOL)online connected:(BOOL)connected billing:(BOOL)billing NS_SWIFT_NAME(claim(online:connected:billing:));
- (void)resolve:(QueueItem *)item outcome:(QueueOutcome)outcome reason:(NSString *)reason;
- (NSString *)statusOnline:(BOOL)online connected:(BOOL)connected billing:(BOOL)billing NS_SWIFT_NAME(status(online:connected:billing:));
@end

NS_ASSUME_NONNULL_END
