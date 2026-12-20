#import "storage/review_table.hpp"
#import "files/duplicates.hpp"
#import "storage/analyzer_private.hpp"

@interface SPCopyRow : NSObject
@property SPDuplicateGroup *group;
@property SPDuplicateFile *file;
@end
@implementation SPCopyRow
@end

@interface SPDuplicateReview : NSObject <NSTableViewDelegate, NSTableViewDataSource>
@property SPAnalyzerWindow *panel;
@property NSTableView *table;
@property NSTextField *summary, *status;
@property NSProgressIndicator *spinner;
@property NSButton *selectExtras, *trash, *close;
@property NSArray<SPCopyRow *> *rows;
@property NSMapTable<SPDuplicateGroup *, SPDuplicateFile *> *keepers;
@property NSMutableSet<SPDuplicateFile *> *marked;
@property NSProgress *task;
- (void)begin:(SPAnalyzer *)analyzer
    directory:(const Directory *)directory
        queue:(dispatch_queue_t)queue
     finished:(void (^)(BOOL commit))finished;
- (void)commit:(SPAnalyzer *)analyzer;
@end

@implementation SPDuplicateReview
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.rows.count;
}
- (BOOL)tableView:(NSTableView *)table isGroupRow:(NSInteger)row {
    return row >= 0 && row < NSInteger(self.rows.count) && self.rows[row].file == nil;
}
- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row {
    return [self tableView:table isGroupRow:row] ? 26 : 45;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)index {
    if (index < 0 || index >= NSInteger(self.rows.count)) return nil;
    SPCopyRow *row = self.rows[index];
    SPDuplicateFile *file = row.file;
    if (!file) {
        NSString *text = [NSString stringWithFormat:@"%@ copies  ·  %@ each", number(row.group.copies.count),
                                                    sizeText(row.group.bytesPerCopy)];
        return label(text, 12, YES);
    }

    BOOL locked = [self.keepers objectForKey:row.group] == file;
    NSButton *mark = [NSButton checkboxWithTitle:@"" target:self action:@selector(mark:)];
    mark.tag = index;
    [mark.widthAnchor constraintEqualToConstant:20].active = YES;
    mark.enabled = !locked;
    mark.state = [self.marked containsObject:file] ? NSControlStateValueOn : NSControlStateValueOff;
    [mark setAccessibilityLabel:[@"Move to Trash: " stringByAppendingString:file.name]];
    mark.toolTip = locked ? @"Keep a different copy to select this one." : @"Select this copy for Trash.";
    NSTextField *title = label(file.name, 13);
    NSTextField *path =
        label(file.url.URLByDeletingLastPathComponent.path.stringByAbbreviatingWithTildeInPath, 11, YES);
    [title setContentHuggingPriority:100 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [path setContentHuggingPriority:100 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *location = stack(@[ title, path ], YES, 1);
    [location setContentHuggingPriority:150 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSButton *keep = [NSButton radioButtonWithTitle:@"Keep" target:self action:@selector(keep:)];
    keep.state = locked ? NSControlStateValueOn : NSControlStateValueOff;
    keep.tag = index;
    [keep.widthAnchor constraintEqualToConstant:62].active = YES;
    keep.toolTip = @"Preserve this copy. At least one must stay in each group.";
    [keep setAccessibilityLabel:[@"Keep " stringByAppendingString:file.url.path]];
    NSTextField *modified = label(dateText(file.modified), 11, YES);
    [modified setContentCompressionResistancePriority:720 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSView *view = stack(@[ mark, location, modified, keep ], NO, 12);
    view.toolTip = file.url.path;
    return view;
}

- (void)update {
    uint64_t bytes = 0;
    for (SPDuplicateFile *file in self.marked) bytes += file.bytes;
    self.trash.enabled = self.marked.count != 0;
    self.selectExtras.title = self.marked.count ? @"Clear Selection" : @"Select Extra Copies";
    self.status.stringValue =
        self.marked.count
            ? [NSString stringWithFormat:@"%@ selected  ·  %@", number(self.marked.count), sizeText(bytes)]
            : @"0 selected";
    self.status.toolTip =
        @"Sizes reflect file contents. Space reclaimed depends on shared storage and when Trash is emptied.";
}
- (void)mark:(NSButton *)sender {
    if (sender.tag < 0 || sender.tag >= NSInteger(self.rows.count)) return;
    SPCopyRow *row = self.rows[sender.tag];
    if (!row.file) return;
    if (sender.state == NSControlStateValueOn && [self.keepers objectForKey:row.group] != row.file)
        [self.marked addObject:row.file];
    else
        [self.marked removeObject:row.file];
    [self update];
}
- (void)keep:(NSButton *)sender {
    if (sender.tag < 0 || sender.tag >= NSInteger(self.rows.count)) return;
    SPCopyRow *row = self.rows[sender.tag];
    if (!row.file) return;
    [self.keepers setObject:row.file forKey:row.group];
    [self.marked removeObject:row.file];
    [self.table reloadData];
    [self update];
}
- (void)toggleExtras:(id)sender {
    if (self.marked.count) {
        [self.marked removeAllObjects];
    } else {
        for (SPCopyRow *row in self.rows)
            if (row.file && row.file != [self.keepers objectForKey:row.group]) [self.marked addObject:row.file];
    }
    [self.table reloadData];
    [self update];
}
- (void)closeReview:(id)sender {
    [self.task cancel];
    if (self.panel.attachedSheet) [self.panel endSheet:self.panel.attachedSheet returnCode:NSModalResponseCancel];
    [self.panel.sheetParent endSheet:self.panel returnCode:NSModalResponseCancel];
}
- (void)confirm:(id)sender {
    if (!self.marked.count) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = self.marked.count == 1
                            ? @"Move this copy to Trash?"
                            : [NSString stringWithFormat:@"Move %@ copies to Trash?", number(self.marked.count)];
    alert.informativeText = @"Each file will be checked again against the copy marked Keep. Tags, dates and other "
                            @"metadata can differ.";
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Move to Trash"].hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.panel
                  completionHandler:^(NSModalResponse result) {
                      if (result == NSAlertSecondButtonReturn)
                          [self.panel.sheetParent endSheet:self.panel returnCode:NSModalResponseOK];
                  }];
}
- (void)commit:(SPAnalyzer *)analyzer {
    NSMutableArray *files = [NSMutableArray new], *keepers = [NSMutableArray new];
    for (SPCopyRow *row in self.rows) {
        if (!row.file || ![self.marked containsObject:row.file]) continue;
        [files addObject:row.file];
        [keepers addObject:[self.keepers objectForKey:row.group]];
    }
    [analyzer trashDuplicates:files keeping:keepers];
}

- (void)showResults:(SPDuplicateScan *)scan {
    [self.spinner stopAnimation:nil];
    self.close.title = @"Done";
    NSString *unread = scan.skipped ? [NSString stringWithFormat:@"  ·  %@ unread", number(scan.skipped)] : @"";
    if (!scan.groups.count) {
        self.summary.stringValue = scan.blockedReason ?: @"No matching files found.";
        self.status.stringValue =
            scan.blockedReason ? @""
                               : [NSString stringWithFormat:@"%@ items checked%@", number(scan.visited), unread];
        return;
    }
    NSMutableArray *rows = [NSMutableArray new];
    self.keepers = [NSMapTable strongToStrongObjectsMapTable];
    self.marked = [NSMutableSet new];
    for (SPDuplicateGroup *group in scan.groups) {
        [self.keepers setObject:group.copies.firstObject forKey:group];
        SPCopyRow *heading = [SPCopyRow new];
        heading.group = group;
        [rows addObject:heading];
        for (SPDuplicateFile *copy in group.copies) {
            SPCopyRow *row = [SPCopyRow new];
            row.file = copy;
            row.group = group;
            [rows addObject:row];
        }
    }
    self.rows = rows;
    self.summary.stringValue = [NSString
        stringWithFormat:@"%@ matching files in %@ %@%@", number(rows.count - scan.groups.count),
                         number(scan.groups.count), scan.groups.count == 1 ? @"group" : @"groups", unread];
    self.selectExtras.hidden = self.trash.hidden = NO;
    [self.table reloadData];
    [self update];
}

- (void)begin:(SPAnalyzer *)analyzer
    directory:(const Directory *)directory
        queue:(dispatch_queue_t)queue
     finished:(void (^)(BOOL commit))finished {
    NSWindow *parent = analyzer.window;
    auto snapshot = analyzer->snapshot;
    NSURL *folder = directoryURL(native(pathOf(*snapshot, *directory)));
    self.panel = [[SPAnalyzerWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 656, 464)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView |
                            NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.panel.minSize = NSMakeSize(540, 340);
    self.panel.titleVisibility = NSWindowTitleHidden;
    self.panel.titlebarAppearsTransparent = YES;
    self.panel.title = @"Find Duplicates";
    NSTextField *title = label([NSString stringWithFormat:@"Duplicates in “%@”", titleFor(folder)], 16);
    title.toolTip = folder.path;
    title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    self.spinner = [NSProgressIndicator new];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.displayedWhenStopped = NO;
    [self.spinner startAnimation:nil];
    self.summary = label(@"Checking sizes…", 12, YES);
    self.status = label(@"Comparing…", 12, YES);
    SPReviewTable *table = [SPReviewTable new];
    __weak SPDuplicateReview *source = self;
    table.pathAt = ^NSString *(NSInteger row) {
        NSArray<SPCopyRow *> *rows = source.rows;
        return row >= 0 && row < NSInteger(rows.count) ? rows[row].file.url.path : nil;
    };
    table.verificationAt = ^SPReviewVerification(NSInteger row) {
        NSArray<SPCopyRow *> *rows = source.rows;
        SPDuplicateFile *item = row >= 0 && row < NSInteger(rows.count) ? rows[row].file : nil;
        if (!item) return nil;
        return ^NSURL *(Item &) {
            return item.unchanged ? item.url : nil;
        };
    };
    self.table = table;
    self.table.style = NSTableViewStyleInset;
    self.table.headerView = nil;
    self.table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    [self.table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"copies"]];
    self.table.dataSource = self;
    self.table.delegate = self;
    [self.table setAccessibilityLabel:@"Matching copies"];
    self.selectExtras = [NSButton buttonWithTitle:@"Select Extra Copies"
                                           target:self
                                           action:@selector(toggleExtras:)];
    self.trash = [NSButton buttonWithTitle:@"Move to Trash…" target:self action:@selector(confirm:)];
    self.trash.hasDestructiveAction = YES;
    self.selectExtras.hidden = self.trash.hidden = YES;
    self.close = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(closeReview:)];
    self.close.keyEquivalent = @"\e";
    NSStackView *body = stack(
        @[
            stack(@[ title, [NSView new], self.spinner ]), self.summary, scroller(self.table), self.status,
            stack(@[ self.selectExtras, [NSView new], self.close, self.trash ])
        ],
        YES, 10, 18);
    body.edgeInsets = NSEdgeInsetsMake(20, 18, 16, 18);
    pin(body, self.panel.contentView);
    NSProgress *task = self.task;
    __weak SPDuplicateReview *weak = self;
    task.cancellationHandler = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [weak closeReview:nil];
        });
    };
    [parent beginSheet:self.panel
        completionHandler:^(NSModalResponse result) {
            BOOL commit = result == NSModalResponseOK && !task.cancelled;
            task.cancellationHandler = nil;
            [task cancel];
            [table closePreview];
            self.panel = nil;
            finished(commit);
        }];
    dispatch_async(queue, ^{
        SPDuplicateScan *scan = [SPDuplicateScan new];
        [scan scan:*snapshot
            folder:*directory
            cancelled:^BOOL {
                return task.cancelled;
            }
            progress:^(NSUInteger visited, NSUInteger compared, NSString *file) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (task.cancelled) return;
                    weak.summary.stringValue =
                        compared ? [NSString stringWithFormat:@"%@ compared  ·  %@", number(compared), file]
                                 : [NSString stringWithFormat:@"%@ items  ·  %@", number(visited), file];
                });
            }];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!task.cancelled) [weak showResults:scan];
        });
    });
}
@end

@implementation SPAnalyzer (Review)
- (void)reviewDuplicates:(const Directory *)directory {
    if (_duplicateReview || !snapshot || !directory || ![self enabled:@selector(duplicates:)]) return;
    SPDuplicateReview *review = [SPDuplicateReview new];
    NSProgress *task = _duplicateReview = [NSProgress discreteProgressWithTotalUnitCount:1];
    review.task = task;
    [self.window.toolbar validateVisibleItems];
    [review begin:self
        directory:directory
            queue:_scans
         finished:^(BOOL commit) {
             if (self->_duplicateReview != task) return;
             self->_duplicateReview = nil;
             if (commit && !self.detached) [review commit:self];
             [self.window.toolbar validateVisibleItems];
             [self refreshIfNeeded];
         }];
}
@end
