#pragma once
#import "storage/analyzer.hpp"

typedef NSURL * (^SPReviewVerification)(Item &);

@interface SPReviewTable : NSTableView
@property(copy) NSString * (^pathAt)(NSInteger);
@property(copy) BOOL (^canResolveRow)(NSInteger);
@property dispatch_queue_t verificationQueue;
@property(copy) SPReviewVerification (^verificationAt)(NSInteger);
@property(copy) void (^showInMap)(void);
- (void)column:(NSString *)key title:(NSString *)title width:(CGFloat)width;
- (void)resolveSelection:(void (^)(NSURL *, Item))completion;
- (void)closePreview;
@end
