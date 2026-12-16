#pragma once
#import "browser/workspace.hpp"
#import "files/archives.hpp"

void extractArchives(NSArray<SPNode *> *items, NSURL *folder, NSArray<NSString *> *members, NSString *revision,
                     NSWindow *window);
void showArchive(SPPane *pane, SPNode *item);

@interface SPWorkspace (Archives)
- (void)compressItems:(NSArray<SPNode *> *)items;
- (void)extractItems:(NSArray<SPNode *> *)items chooseFolder:(BOOL)choose;
- (void)browseArchive:(SPNode *)item;
@end
