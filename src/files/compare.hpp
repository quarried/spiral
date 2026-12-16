#pragma once
#import "files/changes.hpp"

typedef NS_ENUM(NSInteger, SPDifferenceKind) {
    SPNewItem,
    SPSourceNewer,
    SPDestinationNewer,
    SPModified,
    SPDestinationOnly,
    SPNotComparable
};

@interface SPDifference : NSObject
@property NSString *path, *note;
@property SPNode *source, *destination;
@property SPDifferenceKind kind;
@property SPChange *proposal;
@property BOOL checked;
@end

@interface SPComparison : NSObject
@property NSArray<SPDifference *> *differences;
@property NSUInteger compared, matched;
+ (instancetype)compare:(NSURL *)from
                     to:(NSURL *)to
               contents:(BOOL)contents
                 hidden:(BOOL)hidden
               progress:(NSProgress *)progress
                  error:(NSError **)error;
- (NSArray<SPChange *> *)changes;
@end
