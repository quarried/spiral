#pragma once
#import "browser/inspection.hpp"

@interface SPForm : SPInspectionPanel
- (void)showIn:(NSWindow *)window
         title:(NSString *)title
        detail:(NSString *)detail
      controls:(NSArray<NSView *> *)controls
        action:(NSString *)action
        accept:(dispatch_block_t)accept;
@end

void promptForText(NSWindow *window, NSString *title, NSString *detail, NSString *initial, NSString *action,
                   void (^completion)(NSString *));
void editTags(NSWindow *window, NSArray<SPNode *> *items);
