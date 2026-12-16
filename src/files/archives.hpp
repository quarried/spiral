#pragma once
#import "files/changes.hpp"

NSArray<NSString *> *archiveFormats();
BOOL archiveName(NSString *name);
BOOL supportedArchive(SPNode *item);
NSString *archiveMemberPath(NSString *name);
NSString *archiveStem(NSString *filename);
NSArray<NSString *> *archiveContents(SPNode *item, NSProgress *progress, NSError **error);

@interface SPChange (Archives)
- (BOOL)processArchive:(NSError **)error;
@end
