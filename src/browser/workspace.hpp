#pragma once
#import "app/application.hpp"
#import "browser/pane.hpp"
#import "files/plan.hpp"
#import "network/network.hpp"

@class SPFileContext, SPPreview, SPPaneLink, SPLocationEditor;

@interface SPBrowserWindow : NSWindow
@end

@interface SPWorkspace
    : NSWindowController <NSWindowDelegate, NSToolbarDelegate, NSToolbarItemValidation, NSMenuDelegate,
                          NSSearchFieldDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate>
@property NSSplitViewController *split, *panes;
@property NSSplitViewItem *side, *info;
@property SPPane *left, *right, *active;
@property NSDictionary *closedPane;
@property SPPaneLink *linked;
@property BOOL closedFirst;
@property CGFloat lastFraction;
@property NSTableView *sidebar;
@property NSMutableArray<NSDictionary *> *places;
@property NSSearchField *search;
@property SPLocationEditor *locationEditor;
@property NSSegmentedControl *views;
@property SPPreview *preview;
@property NSArray<NSURL *> *previewURLs;
@property NSTextField *details, *filename;
@property NSStackView *transfer, *inspectorActions;
@property NSTextField *operation;
@property NSProgressIndicator *meter;
@property NSProgress *trashCheck;
@property NSButton *pauseTransfer, *stopTransfer, *detailsTransfer;
- (void)syncTransfer;
@property BOOL syncing, pinned;
@property NSString *tabName;
@property NSSharingServicePicker *sharePicker;
- (instancetype)initWithURL:(NSURL *)url state:(NSDictionary *)state;
- (void)sync;
- (void)refresh;
- (void)toggleSplit;
- (void)activate:(SPPane *)pane;
- (SPPane *)other;
- (NSDictionary *)state;
- (void)invoke:(id)sender;
- (void)previewSelection;
- (void)previewItems:(NSArray<SPNode *> *)items;
- (void)alert:(NSString *)title detail:(NSString *)detail;
- (void)prompt:(NSString *)title
       initial:(NSString *)initial
        accept:(NSString *)accept
    completion:(void (^)(NSString *))completion;
@end

inline NSWindow *commandWindow() {
    return NSApp.keyWindow ?: spiralApp().current.window;
}

inline NSPasteboardType const SPPlaceType = @"io.spiral.sidebar-place";

@interface SPWorkspace (Sidebar) <NSTableViewDataSource, NSTableViewDelegate>
- (void)makeSidebar;
- (void)reloadPlaces;
- (void)highlightPlace;
- (NSMenuItem *)sidebarCommand:(NSString *)key;
- (void)addFavorites:(NSArray<NSString *> *)paths at:(NSUInteger)index;
- (void)toggleSection:(NSButton *)sender;
- (void)toggleSectionNamed:(NSString *)title;
- (void)openPlace:(NSDictionary *)place action:(NSString *)action;
- (void)volumesChanged:(NSNotification *)notification;
@end

void setPreference(NSString *key, id value);

@interface SPWorkspace (Location)
- (void)goToFolder:(NSString *)initial;
- (void)editLocation:(SPPane *)pane fromView:(NSView *)anchor;
- (void)endLocationEditing;
@end

@interface SPWorkspace (Documents)
- (void)convertImages:(NSArray<SPNode *> *)items;
- (void)createPDF:(NSArray<SPNode *> *)items;
@end

@interface SPWorkspace (Servers)
- (void)connectServer:(NSDictionary *)server;
- (void)copyServerLocations:(NSArray<NSString *> *)paths;
@end

@interface SPWorkspace (Commands)
- (void)run:(NSString *)key;
- (NSMenu *)context;
- (void)run:(NSString *)key context:(SPFileContext *)context;
- (void)tagItems:(NSArray<SPNode *> *)items tag:(NSString *)tag remove:(BOOL)remove;
@end

@interface SPWorkspace (Applications)
- (void)openFiles:(NSArray<NSURL *> *)urls using:(NSURL *)application;
- (void)openDocuments:(NSArray<SPNode *> *)items;
- (void)openWithTool:(NSString *)key context:(SPFileContext *)context;
@end

@interface SPWorkspace (FileActions)
- (void)manage:(NSString *)key context:(SPFileContext *)context;
@end

@interface SPWorkspace (FolderComparison)
- (void)compareTree:(SPFileContext *)context;
@end

@interface SPWorkspace (Checksum)
- (void)copyChecksums:(NSArray<SPNode *> *)items;
@end

@interface SPWorkspace (Transfers)
- (void)transfer:(NSArray<SPNode *> *)items to:(NSURL *)destination move:(BOOL)move;
- (void)transferURLs:(NSArray<NSURL *> *)urls to:(NSURL *)destination move:(BOOL)move;
@end

@interface SPWorkspace (Rename)
- (void)renameBatch:(NSArray<SPNode *> *)items;
@end
