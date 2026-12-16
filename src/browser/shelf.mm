#import "app/shortcuts.hpp"
#import "browser/inspection.hpp"
#import "browser/file_views.hpp"

@interface SPShelfController : NSWindowController <NSTableViewDataSource, NSTableViewDelegate>
@property NSTableView *table;
@property NSTextField *target, *empty;
@property NSButton *shelfCopy, *moveButton, *remove, *clear;
@property NSArray<SPNode *> *rows;
- (void)refresh;
- (NSArray<SPNode *> *)selection;
- (void)removeItems:(id)sender;
- (void)openItems:(id)sender;
@end

@interface SPShelfList : NSTableView
@property(weak) SPShelfController *owner;
@end

@implementation SPShelfList
- (NSMenu *)menuForRow:(NSInteger)row {
    if (row < 0 || row >= self.numberOfRows) return nil;
    if (![self.selectedRowIndexes containsIndex:row])
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    NSArray<SPNode *> *files = self.owner.selection;
    SPPane *pane = spiralApp().current.active;
    SPFileContext *context = [SPFileContext items:files
                                        directory:files.firstObject.url.URLByDeletingLastPathComponent
                                             pane:pane];
    context.previewWindow = self.window;
    return context.menu;
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    return [self menuForRow:[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]]];
}
- (void)presentSelectionMenu {
    NSInteger row = self.selectedRow;
    if (row >= 0) showMenu([self menuForRow:row], self, [self rectOfRow:row]);
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (void)keyDown:(NSEvent *)event {
    if (contextKey(event)) {
        [self presentSelectionMenu];
        return;
    }
    if (!(event.modifierFlags &
          (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl))) {
        if (event.keyCode == 51 || event.keyCode == 117) {
            [self.owner removeItems:nil];
            return;
        }
        if (event.keyCode == 49 && self.owner.selection.count) {
            [(SPInspectionPanel *)self.window previewFiles:self.owner.selection];
            return;
        }
        if (event.keyCode == 36 || event.keyCode == 76) {
            [self.owner openItems:nil];
            return;
        }
    }
    [super keyDown:event];
}
@end

@implementation SPShelfController
- (instancetype)init {
    NSPanel *panel =
        [[SPInspectionPanel alloc] initWithContentRect:NSMakeRect(0, 0, 448, 356)
                                             styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                       NSWindowStyleMaskResizable | NSWindowStyleMaskUtilityWindow
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    if (!(self = [super initWithWindow:panel])) return nil;
    panel.title = @"Shelf";
    __weak SPShelfController *weak = self;
    ((SPInspectionPanel *)panel).allowsFileChanges = YES;
    ((SPInspectionPanel *)panel).contextProvider = ^SPFileContext * {
        NSArray<SPNode *> *items = weak.selection;
        if (!items.count) return nil;
        SPFileContext *context = [SPFileContext items:items
                                            directory:items.firstObject.url.URLByDeletingLastPathComponent
                                                 pane:spiralApp().current.active];
        context.previewWindow = weak.window;
        return context;
    };
    panel.minSize = NSMakeSize(370, 218);
    panel.floatingPanel = YES;
    panel.releasedWhenClosed = NO;
    [panel center];
    [panel setFrameAutosaveName:@"SpiralShelf"];
    SPShelfList *list = [SPShelfList new];
    list.owner = self;
    list.headerView = nil;
    list.style = NSTableViewStyleInset;
    list.rowHeight = 42;
    list.allowsMultipleSelection = YES;
    list.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    [list addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"files"]];
    list.dataSource = self;
    list.delegate = self;
    list.target = self;
    list.doubleAction = @selector(openItems:);
    [list setAccessibilityLabel:@"Files on the shelf"];
    configureFileDrag(list);
    [list registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    self.table = list;
    NSView *content = [NSView new];
    pin(scroller(list), content);
    self.empty = label(@"Empty Shelf", 13, YES);
    self.empty.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:self.empty];
    [self.empty.centerXAnchor constraintEqualToAnchor:content.centerXAnchor].active = YES;
    [self.empty.centerYAnchor constraintEqualToAnchor:content.centerYAnchor].active = YES;
    self.target = label(@"", 11, YES);
    self.remove =
        iconButton(@"minus.circle", @"Remove selection from the shelf (Delete)", self, @selector(removeItems:));
    self.clear = [NSButton buttonWithTitle:@"Clear" target:self action:@selector(clearItems:)];
    self.clear.toolTip = @"Remove all items from the shelf. Files stay in place.";
    self.shelfCopy = [NSButton buttonWithTitle:@"Copy Here" target:self action:@selector(transferItems:)];
    self.moveButton = [NSButton buttonWithTitle:@"Move Here…" target:self action:@selector(transferItems:)];
    NSStackView *actions =
        stack(@[ self.remove, self.clear, [NSView new], self.shelfCopy, self.moveButton ], NO, 8);
    NSStackView *body = stack(@[ content, self.target, actions ], YES, 8, 12);
    body.edgeInsets = NSEdgeInsetsMake(6, 12, 12, 12);
    pin(body, panel.contentView);
    panel.initialFirstResponder = list;
    return self;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.rows.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPNode *item = self.rows[row];
    NSImageView *icon = [NSImageView imageViewWithImage:typeIcon(item, 28)];
    [icon.widthAnchor constraintEqualToConstant:28].active = YES;
    [icon.heightAnchor constraintEqualToConstant:28].active = YES;
    NSTextField *name = label(item.name, 13);
    NSTextField *path =
        label(item.url.URLByDeletingLastPathComponent.path.stringByAbbreviatingWithTildeInPath, 11, YES);
    NSView *view = stack(@[ icon, stack(@[ name, path ], YES, 1) ], NO, 9);
    view.toolTip = item.url.path;
    return view;
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    return row >= 0 && (NSUInteger)row < self.rows.count ? fileWriter(self.rows[row]) : nil;
}
- (NSDragOperation)tableView:(NSTableView *)table
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)operation {
    if (info.draggingSource == table || !(info.draggingSourceOperationMask & NSDragOperationCopy))
        return NSDragOperationNone;
    [table setDropRow:-1 dropOperation:NSTableViewDropOn];
    return NSDragOperationCopy;
}
- (BOOL)tableView:(NSTableView *)table
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)operation {
    if (info.draggingSource == table) return NO;
    readDraggedFiles(info, ^(NSArray<SPNode *> *items, NSString *problem) {
        if (problem)
            [spiralApp().current alert:@"Couldn’t add these items" detail:problem];
        else
            [spiralApp() collectItems:items];
    });
    return YES;
}
- (NSArray<SPNode *> *)selection {
    NSIndexSet *indices = self.table.selectedRowIndexes;
    return indices.count && indices.lastIndex < self.rows.count ? [self.rows objectsAtIndexes:indices] : @[];
}
- (void)refresh {
    if (![self.rows isEqual:spiralApp().shelf]) {
        NSSet *selected = [NSSet setWithArray:self.selection];
        self.rows = spiralApp().shelf.copy;
        [self.table reloadData];
        NSIndexSet *indices = [self.rows indexesOfObjectsPassingTest:^BOOL(SPNode *item, NSUInteger, BOOL *) {
            return [selected containsObject:item];
        }];
        [self.table selectRowIndexes:indices byExtendingSelection:NO];
    }
    self.empty.hidden = self.rows.count > 0;
    self.clear.enabled = self.rows.count > 0;
    [self updateControls];
}
- (void)updateControls {
    NSUInteger count = self.table.numberOfSelectedRows;
    NSURL *url = spiralApp().current.active.url;
    self.remove.enabled = count > 0;
    self.target.stringValue =
        url ? [NSString stringWithFormat:@"To %@", url.path.stringByAbbreviatingWithTildeInPath]
            : @"No destination";
    self.target.toolTip = url.path;
    self.shelfCopy.enabled = self.moveButton.enabled = self.rows.count && url;
    self.shelfCopy.title = count ? @"Copy Selected" : @"Copy All";
    self.moveButton.title = count ? @"Move Selected…" : @"Move All…";
    self.shelfCopy.toolTip = [@"Copy into " stringByAppendingString:url.path ?: @""];
    self.moveButton.toolTip = [@"Move into " stringByAppendingString:url.path ?: @""];
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    [self updateControls];
}
- (void)transferItems:(NSButton *)sender {
    SPWorkspace *host = spiralApp().current;
    NSArray *items = self.selection.count ? self.selection : self.rows;
    if (!host || !items.count || host.window.attachedSheet) return;
    [host.window makeKeyAndOrderFront:nil];
    [host transfer:items to:host.active.url move:sender == self.moveButton];
}
- (void)openItems:(id)sender {
    NSArray<SPNode *> *items = self.selection;
    if (!items.count) return;
    SPWorkspace *host = spiralApp().current
                            ?: [spiralApp() open:items.firstObject.url.URLByDeletingLastPathComponent
                                             tab:NO
                                           state:nil];
    [host.window makeKeyAndOrderFront:nil];
    [host run:@"open" context:[SPFileContext items:items directory:host.active.url pane:host.active]];
}
- (void)removeItems:(id)sender {
    [spiralApp().shelf removeObjectsInArray:self.selection];
    [spiralApp() reloadSidebars];
}
- (void)clearItems:(id)sender {
    [spiralApp().shelf removeAllObjects];
    [spiralApp() reloadSidebars];
}
@end

@implementation SPApplication (Shelf)
- (void)showShelf {
    if (!self.shelfController) self.shelfController = [SPShelfController new];
    [self.shelfController refresh];
    [self.shelfController showWindow:nil];
}
- (void)refreshShelf {
    if (self.shelfController.window.visible) [self.shelfController refresh];
}
- (void)collectItems:(NSArray<SPNode *> *)items {
    NSMutableSet *paths = [NSMutableSet setWithArray:pathsOf(self.shelf)];
    for (SPNode *node in items) {
        if ([paths containsObject:node.url.path]) continue;
        [self.shelf addObject:node];
        [paths addObject:node.url.path];
    }
    [self reloadSidebars];
}
@end
