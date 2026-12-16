#pragma once
#import "files/changes.hpp"

// All file promises from one drag share a private destination. Publish only
// the files whose writer reported success.
@interface SPDropReceipt : NSObject
@property(readonly) NSURL *url;
- (instancetype)initForFolder:(NSURL *)folder error:(NSError **)error;
- (SPChange *)receive:(NSURL *)file error:(NSError **)error;
@end
