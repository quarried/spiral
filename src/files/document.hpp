#pragma once
#import "files/changes.hpp"

BOOL convertibleImage(SPNode *item);
NSArray<NSString *> *imageFormats();

@interface SPDocument : NSObject
@property NSArray<SPNode *> *inputs;
@property NSString *format;
@property NSUInteger longestSide;
@property double quality;
- (BOOL)writeForChange:(SPChange *)change error:(NSError **)error;
@end
