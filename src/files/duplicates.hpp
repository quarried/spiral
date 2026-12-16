#pragma once
#import "files/changes.hpp"

@interface SPDuplicateGroup : NSObject
@property(readonly) NSArray<SPNode *> *copies;
@property(readonly) uint64_t bytesPerCopy;
- (SPChange *)trash:(SPNode *)copy keeping:(SPNode *)keeper;
@end

using SPScanProgress = void (^)(NSUInteger visited, NSUInteger compared, NSString *filename);

@interface SPDuplicateScan : NSObject
@property(readonly) NSArray<SPDuplicateGroup *> *groups;
@property(readonly) NSUInteger visited, compared, skipped;
@property(readonly) NSError *error;
- (void)scan:(NSURL *)folder
       hidden:(BOOL)hidden
    cancelled:(SPCancelled)cancelled
     progress:(SPScanProgress)progress;
@end
