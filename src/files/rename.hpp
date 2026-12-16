#pragma once
#import "files/changes.hpp"

typedef NS_ENUM(NSInteger, SPRenameMode) {
    SPReplaceText,
    SPAddPrefix,
    SPAddSuffix,
    SPNumberFiles,
    SPLowercase,
    SPUppercase,
    SPTitleCase,
    SPChangeExtension,
    SPRegularExpression
};

struct SPRenameRule {
    SPRenameMode mode;
    NSString *text, *replacement;
    NSInteger start = 1;
    NSInteger digits = 3;
};

@interface SPRenamePlan : NSObject
@property(readonly) NSArray<NSString *> *names;
@property(readonly) NSArray<SPChange *> *changes;
@property(readonly) NSDictionary<NSNumber *, NSString *> *issues;
@property(readonly) NSString *problem;
- (instancetype)initWithItems:(NSArray<SPNode *> *)items rule:(SPRenameRule)rule cancelled:(SPCancelled)cancelled;
@end
