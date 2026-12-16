#pragma once
#import "files/changes.hpp"

@interface SPHistoryStep : NSObject
@property(readonly) NSString *title;
@property(readonly) NSArray<SPChange *> *changes;
+ (instancetype)step:(NSArray<SPChange *> *)changes title:(NSString *)title;
- (BOOL)usesVolume:(NSString *)path;
@end

@interface SPBatch : NSObject
@property(readonly) NSString *title, *file, *problem;
@property(readonly) NSProgress *progress;
@property(readonly) NSUInteger completed, total;
@property(readonly) uint64_t bytes, expected;
@property(readonly) BOOL ended;
@property(readonly) SPHistoryStep *retry;
@property(readonly) SPChange *review;
@property(readonly) NSArray<SPNode *> *trashed;
@end

using SPBatchCompletion = void (^)(SPBatch *batch, NSArray<SPChange *> *completed);

// Mutations and callbacks belong to the main queue. A single worker executes
// filesystem changes in order, including dependent changes in the same batch.
@interface SPTransferQueue : NSObject
@property(copy) dispatch_block_t changed;
@property BOOL verifyCopies;
@property(readonly) SPBatch *current;
@property(readonly) NSArray<SPBatch *> *pending, *history;
@property(readonly) SPHistoryStep *undo, *redo;
@property(readonly) NSUInteger undoCount;
- (BOOL)enqueue:(SPHistoryStep *)step completion:(SPBatchCompletion)completion;
- (NSArray<SPChange *> *)restoresFor:(NSArray<SPNode *> *)items requireAll:(BOOL)all;
- (BOOL)usesVolume:(NSString *)path;
- (void)togglePause;
- (void)cancel:(SPBatch *)batch;
- (void)clearHistory;
@end
