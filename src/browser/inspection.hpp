#pragma once
#import "browser/drag.hpp"

// File references in review sheets support inspection without changing the pending operation.
@interface SPInspectionPanel : NSPanel <QLPreviewPanelDataSource, SPFileCommandSource>
@property(copy) SPFileContext * (^contextProvider)(void);
@property BOOL allowsFileChanges;
@property(copy) void (^recordShortcut)(NSEvent *);
- (void)previewFiles:(NSArray<SPNode *> *)files;
@end

@interface SPInspectionTable : NSTableView
@property(copy) SPNode * (^fileAt)(NSInteger row, NSString *column);
@end

@interface SPPreview : NSView
@property(readonly) SPFileIcon *icon;
- (void)display:(NSArray<SPNode *> *)items pane:(SPPane *)pane;
@end
