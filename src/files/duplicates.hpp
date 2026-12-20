#pragma once
#import "files/contents.hpp"
#include "listing.hpp"

@interface SPDuplicateFile : NSObject
@property(readonly) NSURL *url;
@property(readonly) NSDate *created, *modified;
@property(readonly) NSString *name;
@property(readonly) uint64_t bytes;
@property(readonly) dev_t device;
@property(readonly) ino_t inode, parent;
- (BOOL)unchanged;
- (BOOL)matches:(SPDuplicateFile *)keeper cancelled:(SPCancelled)cancelled;
@end

@interface SPDuplicateGroup : NSObject
@property(readonly) NSArray<SPDuplicateFile *> *copies;
@property(readonly) uint64_t bytesPerCopy;
@end

using SPScanProgress = void (^)(NSUInteger visited, NSUInteger compared, NSString *filename);

@interface SPDuplicateScan : NSObject
@property(readonly) NSArray<SPDuplicateGroup *> *groups;
@property(readonly) NSUInteger visited, compared, skipped;
@property(readonly) NSString *blockedReason;
- (void)scan:(const spiral::Scan &)scan
       folder:(const spiral::Directory &)folder
    cancelled:(SPCancelled)cancelled
     progress:(SPScanProgress)progress;
@end
