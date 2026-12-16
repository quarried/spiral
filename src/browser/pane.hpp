#pragma once
#import "common.hpp"
#import "files/catalog.hpp"

@class SPWorkspace, SPPane, SPPathBar, SPFileIcon;

inline NSArray *viewNames() {
    return @[ @"Icons", @"List", @"Columns", @"Gallery" ];
}
inline NSArray *sortKeys() {
    return @[ @"name", @"modified", @"size", @"kind", @"created", @"added" ];
}
inline NSArray *sortNames() {
    return @[ @"Name", @"Date Modified", @"Size", @"Kind", @"Date Created", @"Date Added" ];
}
inline NSURL *automaticPreviewURL(SPNode *item) {
    if (item.unavailable || (item.remote && ![prefs() boolForKey:@"NetworkThumbnails"])) return nil;
    return item.url;
}
inline NSArray *pathsOf(NSArray *items) {
    return [items valueForKeyPath:@"url.path"];
}

// Derived once per selection. Menu and toolbar validation must not resolve
// every path again for each enabled command.
struct SPSelectionTraits {
    bool movable = true, writable = true, folders = true, files = true, checksum = true, remote = true;
    bool images = true, printable = true, taggable = true;
    SPSelectionTraits() = default;
    explicit SPSelectionTraits(NSArray<SPNode *> *items);
};

@interface SPPane : NSViewController <NSCollectionViewDataSource, NSCollectionViewDelegate>
@property(weak) SPWorkspace *host;
@property NSURL *url;
@property NSString *query, *sortKey;
@property BOOL hidden, recursive, ascending, loading;
@property NSInteger mode;
@property CGFloat iconSize;
@property NSInteger density;
@property NSMutableSet<NSString *> *visibleColumns;
@property NSMutableSet<NSString *> *pinnedColumns;
@property SPListing *listing;
@property NSMutableArray<NSDictionary *> *past, *future;
@property(nonatomic, copy) NSArray<SPNode *> *chosen;
@property(readonly) SPSelectionTraits selectionTraits;
@property NSOutlineView *list;
@property NSCollectionView *icons;
@property NSStackView *banner;
@property SPFileIcon *folderIcon;
@property NSTextField *heading, *summary;
@property SPPathBar *path;
@property NSProgressIndicator *spinner;
@property NSView *body;
@property NSButton *scope, *clearFilter, *linkIndicator;
@property NSArray *pendingSelection;
@property(weak) NSTextField *nameField;
@property SPNode *editingItem;
- (NSTextField *)selectedLabel;
- (void)endRename;
- (instancetype)initWithHost:(SPWorkspace *)host;
- (void)go:(NSURL *)url;
- (void)revealItem:(SPNode *)node;
- (void)visit:(NSURL *)url query:(NSString *)query recursive:(BOOL)recursive select:(NSArray *)paths;
- (void)step:(BOOL)back;
- (void)jumpBy:(NSInteger)offset;
- (NSMenu *)historyMenu;
- (void)reload;
- (BOOL)displaysChangesIn:(NSSet<NSString *> *)folders;
- (void)refilter;
- (BOOL)indexed;
- (BOOL)networkLocation;
- (void)filter:(NSString *)text;
- (void)style;
- (void)adaptColumns;
- (void)zoom:(NSInteger)steps;
- (void)fitZoom;
- (void)adjustItemSize;
- (void)focus;
- (void)activate;
- (void)selectPaths:(NSArray *)paths;
- (void)sync;
- (SPNode *)itemAtRow:(NSInteger)row;
- (NSArray<SPNode *> *)visibleItems;
- (NSProgress *)readChildren:(NSURL *)url completion:(void (^)(SPListing *))completion;
- (void)sortUsing:(NSSortDescriptor *)sort;
- (NSDictionary *)state;
- (void)restore:(NSDictionary *)state;
- (void)stop;
@end

@interface SPPane (InlineRename) <NSTextFieldDelegate>
- (BOOL)beginRename;
- (void)cancelRename;
@end

BOOL historyGesture(SPPane *pane, BOOL back);
BOOL pointerAction(SPPane *pane, NSEvent *event, NSInteger row);
BOOL pressurePreview(SPPane *pane, NSEvent *event, NSInteger row);
NSScrollView *browserScroller(NSView *document, SPPane *pane);
