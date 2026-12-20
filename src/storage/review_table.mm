#import "storage/review_table.hpp"

@implementation SPReviewTable {
    NSUInteger _request;
    BOOL _previewPending;
}
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.style = NSTableViewStyleInset;
    self.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    self.target = self;
    self.doubleAction = @selector(activate:);
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(selectionChanged:)
                                               name:NSTableViewSelectionDidChangeNotification
                                             object:self];
    return self;
}
- (void)column:(NSString *)key title:(NSString *)title width:(CGFloat)width {
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
    column.title = title;
    column.width = width;
    column.minWidth = MIN(68, width);
    [self addTableColumn:column];
}
- (BOOL)canResolveSelection {
    NSInteger row = self.selectedRow;
    return self.numberOfSelectedRows == 1 && self.verificationAt && self.pathAt && self.pathAt(row) &&
           (!self.canResolveRow || self.canResolveRow(row));
}
- (void)selectionChanged:(NSNotification *)note {
    [self closePreview];
}
- (void)closePreview {
    ++_request;
    _previewPending = NO;
    SPAnalyzerWindow *window = (SPAnalyzerWindow *)self.window;
    if (!window.previewURL) return;
    window.previewURL = nil;
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (panel.dataSource == window) [panel orderOut:nil];
}
- (void)resolveSelection:(void (^)(NSURL *, Item))completion {
    if (!self.canResolveSelection) {
        completion(nil, {});
        return;
    }
    NSInteger row = self.selectedRow;
    auto verify = self.verificationAt(row);
    if (!verify) {
        completion(nil, {});
        return;
    }
    NSString *path = self.pathAt(row);
    NSWindow *window = self.window;
    auto request = ++_request;
    __weak SPReviewTable *weak = self;
    dispatch_async(self.verificationQueue ?: dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        Item item;
        NSURL *url = verify(item);
        dispatch_async(dispatch_get_main_queue(), ^{
            SPReviewTable *table = weak;
            if (!table || table->_request != request) return;
            if (table.window != window || !window.visible || !table.canResolveSelection ||
                table.selectedRow != row || ![path isEqual:table.pathAt(row)]) {
                table->_previewPending = NO;
                return;
            }
            completion(url, item);
        });
    });
}
- (void)copy:(id)sender {
    if (!self.pathAt) return;
    NSMutableArray *paths = [NSMutableArray new];
    [self.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *) {
        NSString *path = self.pathAt(i);
        if (path) [paths addObject:path];
    }];
    copyText([paths componentsJoinedByString:@"\n"]);
}
- (void)activate:(id)sender {
    if (self.numberOfSelectedRows != 1) return;
    if (self.showInMap)
        self.showInMap();
    else
        [self preview:nil];
}
- (void)preview:(id)sender {
    SPAnalyzerWindow *window = (SPAnalyzerWindow *)self.window;
    QLPreviewPanel *panel = window.previewURL ? QLPreviewPanel.sharedPreviewPanel : nil;
    if (_previewPending || (panel.visible && panel.dataSource == window)) {
        [self closePreview];
        return;
    }
    _previewPending = YES;
    __weak SPReviewTable *weak = self;
    [self resolveSelection:^(NSURL *url, Item) {
        SPReviewTable *table = weak;
        if (!table) return;
        table->_previewPending = NO;
        if (!url || !window.keyWindow) return;
        window.previewURL = url;
        QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
        [panel makeKeyAndOrderFront:nil];
        [panel reloadData];
    }];
}
- (void)reveal:(id)sender {
    _previewPending = NO;
    [self resolveSelection:^(NSURL *url, Item) {
        if (url) [desktop() activateFileViewerSelectingURLs:@[ url ]];
    }];
}
- (NSMenu *)selectionMenu {
    if (!self.numberOfSelectedRows || !self.pathAt || !self.pathAt(self.selectedRow)) return nil;
    NSMenu *menu = [NSMenu new];
    if (self.canResolveSelection) {
        if (self.showInMap) addAction(menu, @"Show in Map", @"square.grid.3x3", @selector(activate:), self);
        addAction(menu, @"Quick Look", @"eye", @selector(preview:), self);
        addAction(menu, @"Reveal in Finder", @"finder", @selector(reveal:), self);
    }
    addAction(menu, self.numberOfSelectedRows == 1 ? @"Copy Path" : @"Copy Paths", @"doc.on.doc", @selector(copy:),
              self);
    return menu;
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSInteger row = [self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]];
    if (row < 0 || !self.pathAt || !self.pathAt(row)) return nil;
    if (![self.selectedRowIndexes containsIndex:row])
        [self selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    return self.selectionMenu;
}
- (void)showContextMenuForSelection:(id)sender {
    [self presentSelectionMenu];
}
- (void)presentSelectionMenu {
    if (self.selectedRow >= 0) showMenu(self.selectionMenu, self, [self rectOfRow:self.selectedRow]);
}
- (void)keyDown:(NSEvent *)event {
    if (contextKey(event))
        [self presentSelectionMenu];
    else if (event.keyCode == 36 || event.keyCode == 76)
        [self activate:nil];
    else if (event.keyCode == 49)
        [self preview:nil];
    else
        [super keyDown:event];
}
@end
