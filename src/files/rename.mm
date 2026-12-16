#import "files/rename.hpp"
#include <algorithm>

static NSString *proposedName(SPNode *item, SPRenameRule rule, NSUInteger index, NSRegularExpression *pattern) {
    NSString *name = item.name;
    NSString *stem = item.folder ? name : name.stringByDeletingPathExtension;
    NSString *ext = item.folder ? @"" : name.pathExtension;
    switch (rule.mode) {
    case SPReplaceText:
        return rule.text.length ? [name stringByReplacingOccurrencesOfString:rule.text withString:rule.replacement]
                                : name;
    case SPAddPrefix:
        return [rule.text stringByAppendingString:name];
    case SPAddSuffix:
        stem = [stem stringByAppendingString:rule.text];
        break;
    case SPNumberFiles:
        stem = [NSString stringWithFormat:@"%@%0*lu", rule.text, int(std::clamp<NSInteger>(rule.digits, 1, 9)),
                                          (unsigned long)(rule.start + index)];
        break;
    case SPLowercase:
        stem = stem.lowercaseString;
        break;
    case SPUppercase:
        stem = stem.uppercaseString;
        break;
    case SPTitleCase:
        stem = stem.capitalizedString;
        break;
    case SPChangeExtension:
        if (item.folder) return name;
        ext = [rule.text hasPrefix:@"."] ? [rule.text substringFromIndex:1] : rule.text;
        break;
    case SPRegularExpression:
        return pattern ? [pattern stringByReplacingMatchesInString:name
                                                           options:0
                                                             range:NSMakeRange(0, name.length)
                                                      withTemplate:rule.replacement]
                       : name;
    }
    return ext.length ? [stem stringByAppendingPathExtension:ext] : stem;
}

@implementation SPRenamePlan
- (instancetype)initWithItems:(NSArray<SPNode *> *)items rule:(SPRenameRule)rule cancelled:(SPCancelled)cancelled {
    if (!(self = [super init])) return nil;
    if (topLevelItems(items).count != items.count) _problem = @"Rename folders and their contents separately.";
    NSRegularExpression *pattern = nil;
    if (rule.mode == SPRegularExpression && rule.text.length) {
        pattern = [NSRegularExpression regularExpressionWithPattern:rule.text options:0 error:nil];
        if (!pattern) _problem = @"Check the regular expression.";
    }
    NSMutableArray *names = [NSMutableArray arrayWithCapacity:items.count];
    NSMutableArray<SPChange *> *changes = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSNumber *> *reserved = [NSMutableDictionary new];
    NSMutableDictionary<NSNumber *, NSString *> *issues = [NSMutableDictionary new];
    for (NSUInteger index = 0; index < items.count; ++index) {
        @autoreleasepool {
            if (cancelled && cancelled()) return nil;
            SPNode *item = items[index];
            NSString *name = proposedName(item, rule, index, pattern) ?: @"";
            [names addObject:name];
            if (!validName(name)) {
                issues[@(index)] = @"Invalid name";
                continue;
            }
            NSURL *target = childURL(item.url.URLByDeletingLastPathComponent, name);
            NSString *key = target.path.precomposedStringWithCanonicalMapping.lowercaseString;
            NSNumber *duplicate = reserved[key];
            if (duplicate) {
                issues[@(index)] = issues[duplicate] = @"Duplicate name";
                continue;
            }
            reserved[key] = @(index);
            if ([name isEqual:item.name]) continue;
            if (![item.identity isEqual:fileIdentity(item.url)]) {
                issues[@(index)] = @"Source changed";
                continue;
            }
            NSString *occupant = fileIdentity(target);
            if (occupant &&
                (![occupant isEqual:item.identity] || [name caseInsensitiveCompare:item.name] != NSOrderedSame)) {
                issues[@(index)] = @"Name in use";
                continue;
            }
            [changes addObject:[SPChange action:SPMove node:item to:target]];
        }
    }
    _names = names.copy;
    _issues = issues.copy;
    _changes = issues.count || _problem ? @[] : changes.copy;
    return self;
}
@end
