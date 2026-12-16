#pragma once
#import "files/catalog.hpp"

@interface SPDetails : NSObject
@property SPNode *item;
@property NSDictionary *attributes, *resources, *metadata;
@property NSString *revision, *original;
@property NSUInteger aclEntries;
+ (instancetype)read:(NSURL *)url expected:(NSString *)identity error:(NSError **)error;
- (NSString *)accessRuleText;
@end

struct SPContentsSize {
    uint64_t logical = 0, allocated = 0, entries = 0, skipped = 0, shared = 0;
};

SPContentsSize measureContents(NSArray<SPNode *> *nodes, NSProgress *progress);
NSDictionary *iCloudResources(NSURL *url);
NSString *iCloudStatus(NSDictionary *values);
BOOL canRemoveDownload(NSDictionary *values);
NSString *changeDownload(SPNode *item, BOOL remove);
