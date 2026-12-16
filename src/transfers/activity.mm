#import "browser/workspace.hpp"
#import "storage/analyzer.hpp"
#import "browser/utility.hpp"
#import "network/sftp_view.hpp"

static NSString *batchStatus(SPBatch *batch) {
    if ([batch.review isKindOfClass:SPServerTransfer.class]) return @"Review Upload";
    if (batch.review) return @"Review Both Locations";
    if (batch.progress.cancelled && batch.completed < batch.total) return @"Cancelled";
    if (batch.ended)
        return [NSString stringWithFormat:@"%@ of %@ completed", number(batch.completed), number(batch.total)];
    if (batch.progress.paused) return @"Paused";
    if (batch != spiralApp().transfers.current) return @"Queued";
    if (batch.expected)
        return [NSString stringWithFormat:@"%@ of %@", sizeText(batch.bytes), sizeText(batch.expected)];
    if (batch.bytes) return sizeText(batch.bytes);
    if (!batch.completed) return @"Starting…";
    return [NSString stringWithFormat:@"%@ of %@ items", number(batch.completed), number(batch.total)];
}

@interface SPActivityController : NSWindowController <NSTableViewDelegate, NSTableViewDataSource>
@property SPUtilityList *table;
@property NSArray<SPBatch *> *rows;
@property NSButton *pause, *stop, *retry, *clear, *review;
@property NSTextField *details;
@property NSProgressIndicator *meter;
- (void)refresh;
- (void)selectBatch:(SPBatch *)batch;
@end

@implementation SPApplication (Operations)
- (void)reviewPutBack:(NSArray<SPChange *> *)changes inWindow:(NSWindow *)window {
    if (!changes.count || !window || window.attachedSheet) return;
    NSAlert *review = [NSAlert new];
    review.messageText = changes.count == 1
                             ? [NSString stringWithFormat:@"Put “%@” back?", leaf(changes.firstObject.destination)]
                             : [NSString stringWithFormat:@"Put %@ items back?", number(changes.count)];
    NSMutableArray *paths = [NSMutableArray new];
    for (SPChange *change in changes) {
        if (paths.count == 6) {
            [paths addObject:[NSString stringWithFormat:@"and %@ more", number(changes.count - 6)]];
            break;
        }
        [paths addObject:change.destination.path.stringByAbbreviatingWithTildeInPath];
    }
    review.informativeText = [NSString
        stringWithFormat:
            @"%@\n\nIf an original folder changed or a name is taken, Spiral will stop and keep both items.",
            [paths componentsJoinedByString:@"\n"]];
    [review addButtonWithTitle:@"Cancel"];
    [review addButtonWithTitle:@"Put Back"];
    [review beginSheetModalForWindow:window
                   completionHandler:^(NSModalResponse response) {
                       if (response == NSAlertSecondButtonReturn) [self submit:changes title:@"Put Back"];
                   }];
}
- (void)showTransfers {
    if (!self.activityController) self.activityController = [SPActivityController new];
    [self.activityController showWindow:nil];
    [self.activityController refresh];
    if (self.transferIssue) {
        [self.activityController selectBatch:self.transferIssue];
        self.transferIssue = nil;
        [self sync];
    }
    updateServerTransfers();
}
- (void)controlTransfer:(NSString *)action {
    if ([action isEqual:@"stop"])
        [self.transfers cancel:self.transfers.current];
    else
        [self.transfers togglePause];
}
- (void)progressChanged {
    SPBatch *batch = self.transfers.current;
    if (self.transferIssue && ![self.transfers.history containsObject:self.transferIssue])
        self.transferIssue = nil;
    if (!batch)
        self.activity = nil;
    else if (batch.progress.cancelled)
        self.activity = @"Stopping…";
    else if (batch.progress.paused)
        self.activity = @"Paused";
    else if (batch.total == 1)
        self.activity = batch.title;
    else
        self.activity =
            [NSString stringWithFormat:@"%@  %@/%@", batch.title, number(batch.completed), number(batch.total)];
    if (batch) {
        for (SPWorkspace *host in self.windows) [host syncTransfer];
    } else {
        [self sync];
    }
    if (self.activityController.window.visible) [self.activityController refresh];
    updateServerTransfers();
}
- (void)submit:(NSArray<SPChange *> *)changes title:(NSString *)title {
    if (changes.count) [self submitStep:[SPHistoryStep step:changes title:title]];
}
- (void)submitStep:(SPHistoryStep *)step {
    for (NSString *path in self.ejecting)
        if ([step usesVolume:path]) {
            [self.current alert:@"The volume is ejecting" detail:@"Reconnect it before starting this operation."];
            return;
        }
    __weak SPWorkspace *owner = self.current;
    __weak SPApplication *weak = self;
    self.transfers.verifyCopies = [prefs() boolForKey:@"VerifyCopies"];
    BOOL accepted = [self.transfers enqueue:step
                                 completion:^(SPBatch *batch, NSArray<SPChange *> *changes) {
                                     if (batch.review.action == SPMove)
                                         changes = [changes arrayByAddingObject:batch.review];
                                     if (changes.count) [weak reconcile:changes owner:owner];
                                     if (batch.problem.length) {
                                         if (weak.activityController.window.visible) {
                                             [weak.activityController refresh];
                                             [weak.activityController selectBatch:batch];
                                         } else {
                                             weak.transferIssue = batch;
                                         }
                                     }
                                 }];
    if (accepted)
        [self sync];
    else
        [self.current alert:@"The undo history changed" detail:@"Review the latest action in the Edit menu."];
}

@end

@implementation SPActivityController
- (instancetype)init {
    NSPanel *window = [[SPInspectionPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 512, 390)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    window.title = @"Transfers";
    window.releasedWhenClosed = NO;
    window.hidesOnDeactivate = NO;
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    [window setFrameAutosaveName:@"SpiralTransfers"];
    window.minSize = NSMakeSize(420, 300);
    if (![window setFrameUsingName:@"SpiralTransfers"]) [window center];
    self.table = [SPUtilityList new];
    self.table.allowsMultipleSelection = NO;
    __weak SPActivityController *weak = self;
    self.table.selectionMenu = ^{
        return [weak menu];
    };
    self.table.copyRows = ^{
        [weak copyDetails:nil];
    };
    self.table.openRows = ^{
        [weak reviewBoth:nil];
    };
    self.table.style = NSTableViewStyleInset;
    self.table.rowHeight = 43;
    self.table.headerView = nil;
    [self.table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"transfer"]];
    self.table.dataSource = self;
    self.table.delegate = self;
    [self.table setAccessibilityLabel:@"Current and recent transfers"];
    self.details = [NSTextField wrappingLabelWithString:@""];
    self.details.selectable = YES;
    self.details.font = [NSFont systemFontOfSize:12];
    self.details.textColor = NSColor.secondaryLabelColor;
    self.details.maximumNumberOfLines = 4;
    [self.details.heightAnchor constraintGreaterThanOrEqualToConstant:16].active = YES;
    self.meter = [NSProgressIndicator new];
    self.meter.indeterminate = NO;
    self.meter.controlSize = NSControlSizeSmall;
    [self.meter setAccessibilityLabel:@"Transfer progress"];
    self.pause = [NSButton buttonWithTitle:@"Pause" target:self action:@selector(pauseBatch:)];
    self.stop = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelBatch:)];
    self.retry = [NSButton buttonWithTitle:@"Retry" target:self action:@selector(retryBatch:)];
    self.review = [NSButton buttonWithTitle:@"Review Both Locations" target:self action:@selector(reviewBoth:)];
    self.review.toolTip = @"Open the source and destination side by side in a new window.";
    self.clear = [NSButton buttonWithTitle:@"Clear Finished" target:self action:@selector(clearFinished:)];
    NSView *info = stack(
        @[
            self.meter, self.details,
            stack(@[ self.clear, [NSView new], self.review, self.pause, self.stop, self.retry ])
        ],
        YES, 11, 16);
    ((NSStackView *)info).edgeInsets = NSEdgeInsetsMake(10, 16, 14, 16);
    NSBox *line = [NSBox new];
    line.boxType = NSBoxSeparator;
    pin(stack(@[ scroller(self.table), line, info ], YES, 0), window.contentView);
    return self;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.rows.count;
}
- (SPBatch *)selection {
    NSInteger row = self.table.selectedRow;
    return row >= 0 && (NSUInteger)row < self.rows.count ? self.rows[row] : nil;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPBatch *batch = self.rows[row];
    BOOL running = batch == spiralApp().transfers.current;
    NSString *glyph = batch.problem              ? @"exclamationmark.triangle"
                      : batch.progress.cancelled ? @"xmark.circle"
                      : batch.ended              ? @"checkmark.circle"
                      : batch.progress.paused    ? @"pause.circle"
                      : running                  ? @"arrow.down.circle"
                                                 : @"clock";
    NSImageView *icon = iconView(symbol(glyph));
    icon.contentTintColor = batch.problem ? NSColor.systemOrangeColor
                            : running     ? NSColor.controlAccentColor
                                          : NSColor.secondaryLabelColor;
    [icon.widthAnchor constraintEqualToConstant:22].active = YES;
    NSString *status = batchStatus(batch);
    NSTextField *name = label(batch.title, 13);
    name.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    NSStackView *title = stack(@[ name, label(batch.file.lastPathComponent ?: @"", 11, YES) ], YES, 1);
    [title setContentHuggingPriority:170 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSTextField *description = label(status ?: @"", 11, YES);
    [description setContentCompressionResistancePriority:740
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSView *rowView = stack(@[ icon, title, [NSView new], description ], NO, 8);
    rowView.toolTip = batch.problem ?: batch.file;
    return rowView;
}
- (void)selectBatch:(SPBatch *)batch {
    NSUInteger index = [self.rows indexOfObjectIdenticalTo:batch];
    if (index == NSNotFound) return;
    [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:index] byExtendingSelection:NO];
    [self.table scrollRowToVisible:index];
    [self controls];
}
- (void)refresh {
    SPBatch *selection = self.selection;
    SPApplication *app = spiralApp();
    NSMutableArray *all = [NSMutableArray new];
    if (app.transfers.current) [all addObject:app.transfers.current];
    [all addObjectsFromArray:app.transfers.pending];
    [all addObjectsFromArray:app.transfers.history];
    if (![all isEqual:self.rows]) {
        self.rows = all;
        [self.table reloadData];
        if (all.count) {
            NSUInteger index = selection ? [all indexOfObjectIdenticalTo:selection] : NSNotFound;
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:index == NSNotFound ? 0 : index]
                    byExtendingSelection:NO];
        }
    } else if (app.transfers.current) {
        [self.table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:0]
                              columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    }
    [self controls];
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    [self controls];
}
- (void)controls {
    SPBatch *batch = self.selection;
    BOOL running = batch && batch == spiralApp().transfers.current;
    self.details.stringValue = batch.problem ?: batch.file ?: @"No recent transfers";
    self.details.toolTip = batch.problem ?: batch.file;
    self.meter.hidden = !running;
    self.meter.doubleValue = batch.progress.fractionCompleted * 100;
    self.clear.enabled = spiralApp().transfers.history.count > 0;
    self.pause.hidden = !running;
    self.pause.enabled = !batch.progress.cancelled;
    self.pause.title = batch.progress.paused ? @"Resume" : @"Pause";
    self.stop.hidden = !batch || batch.ended;
    self.stop.enabled = !batch.progress.cancelled;
    self.retry.hidden = !batch.retry;
    self.retry.title = batch.review ? @"Continue" : @"Retry";
    self.review.hidden = !batch.review;
    BOOL remote = [batch.review isKindOfClass:SPServerTransfer.class];
    self.review.title = remote ? @"Review Upload" : @"Review Both Locations";
    self.review.toolTip = remote ? @"Reconnect read-only to inspect the upload and its temporary file."
                                 : @"Open the source and destination side by side in a new window.";
}
- (NSMenu *)menu {
    SPBatch *batch = self.selection;
    if (!batch) return nil;
    NSMenu *menu = [NSMenu new];
    if ([spiralApp().transfers restoresFor:batch.trashed requireAll:NO].count)
        addAction(menu, @"putBack", @"Put Back…", @"arrow.uturn.backward", @selector(restoreItems:), self);
    if (batch.review)
        addAction(menu, @"review", self.review.title,
                  [batch.review isKindOfClass:SPServerTransfer.class] ? @"server.rack" : @"rectangle.split.2x1",
                  @selector(reviewBoth:), self);
    if (batch.retry) addAction(menu, @"retry", self.retry.title, @"arrow.clockwise", @selector(retryBatch:), self);
    if (!batch.ended && !batch.progress.cancelled) {
        if (batch == spiralApp().transfers.current)
            addAction(menu, @"pause", self.pause.title, batch.progress.paused ? @"play" : @"pause",
                      @selector(pauseBatch:), self);
        addAction(menu, @"stop", @"Cancel Transfer", @"xmark.circle", @selector(cancelBatch:), self);
    }
    if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem];
    addAction(menu, @"copy", @"Copy Details", @"doc.on.doc", @selector(copyDetails:), self).keyEquivalent = @"c";
    for (NSMenuItem *item in menu.itemArray)
        if (!item.isSeparatorItem) item.representedObject = batch;
    return menu;
}
- (SPBatch *)batchFor:(id)sender {
    return [sender isKindOfClass:NSMenuItem.class] ? [sender representedObject] : self.selection;
}
- (void)restoreItems:(id)sender {
    SPApplication *app = spiralApp();
    [app reviewPutBack:[app.transfers restoresFor:[self batchFor:sender].trashed requireAll:NO]
              inWindow:self.window];
}
- (void)reviewBoth:(id)sender {
    SPChange *change = [self batchFor:sender].review;
    if ([change isKindOfClass:SPServerTransfer.class]) {
        reviewUpload((SPServerTransfer *)change);
        return;
    }
    NSURL *left = change.source, *right = change.destination ?: change.pairedCopy;
    if (!left || !right) return;
    SPWorkspace *host = [spiralApp() open:left.URLByDeletingLastPathComponent tab:NO state:nil];
    if (!host.right) [host toggleSplit];
    [host.left visit:left.URLByDeletingLastPathComponent query:@"" recursive:NO select:@[ left.path ]];
    [host.right visit:right.URLByDeletingLastPathComponent query:@"" recursive:NO select:@[ right.path ]];
    [host.left focus];
}
- (void)copyDetails:(id)sender {
    SPBatch *batch = [self batchFor:sender];
    copyText(batch.problem ?: batch.file);
}
- (void)pauseBatch:(id)sender {
    if ([self batchFor:sender] == spiralApp().transfers.current) [spiralApp() controlTransfer:@"pause"];
}
- (void)cancelBatch:(id)sender {
    [spiralApp().transfers cancel:[self batchFor:sender]];
}
- (void)retryBatch:(id)sender {
    SPHistoryStep *retry = [self batchFor:sender].retry;
    if (retry) [spiralApp() submitStep:retry];
}
- (void)clearFinished:(id)sender {
    [spiralApp().transfers clearHistory];
}
@end
