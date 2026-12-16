#import "browser/inspection.hpp"
#import "files/duplicates.hpp"
#import "storage/analyzer.hpp"

@interface SPCopyRow : NSObject
@property SPDuplicateGroup *group;
@property SPNode *file;
@end
@implementation SPCopyRow
@end

@interface SPDuplicateReview : NSObject <NSTableViewDelegate, NSTableViewDataSource>
@property NSPanel *panel;
@property NSTableView *table;
@property NSTextField *summary, *status;
@property NSProgressIndicator *spinner;
@property NSButton *selectExtras, *trash, *close;
@property NSArray<SPCopyRow *> *rows;
@property NSMapTable<SPDuplicateGroup *, SPNode *> *keepers;
@property NSMutableSet<SPNode *> *marked;
@property NSProgress *task;
@end

@implementation SPDuplicateReview
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || row >= [self numberOfRowsInTableView:table]) return nil;
    return fileWriter(self.rows[row].file);
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.rows.count;
}
- (BOOL)tableView:(NSTableView *)table isGroupRow:(NSInteger)row {
    return self.rows[row].file == nil;
}
- (CGFloat)tableView:(NSTableView *)table heightOfRow:(NSInteger)row {
    return self.rows[row].file ? 45 : 26;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)index {
    SPCopyRow *row = self.rows[index];
    SPNode *file = row.file;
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
    for (SPNode *file in self.marked) bytes += file.size.unsignedLongLongValue;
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
    SPCopyRow *row = self.rows[sender.tag];
    if (sender.state == NSControlStateValueOn && [self.keepers objectForKey:row.group] != row.file)
        [self.marked addObject:row.file];
    else
        [self.marked removeObject:row.file];
    [self update];
}
- (void)keep:(NSButton *)sender {
    SPCopyRow *row = self.rows[sender.tag];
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
    [alert addButtonWithTitle:@"Move to Trash"].hasDestructiveAction = YES;
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.panel
                  completionHandler:^(NSModalResponse result) {
                      if (result == NSAlertFirstButtonReturn)
                          [self.panel.sheetParent endSheet:self.panel returnCode:NSModalResponseOK];
                  }];
}
- (void)commit:(NSWindow *)parent {
    NSMutableArray<SPChange *> *changes = [NSMutableArray new];
    for (SPCopyRow *row in self.rows) {
        if (!row.file || ![self.marked containsObject:row.file]) continue;
        SPChange *change = [row.group trash:row.file keeping:[self.keepers objectForKey:row.group]];
        if (change) [changes addObject:change];
    }
    if (!changes.count) return;
    SPApplication *app = spiralApp();
    if (parent == app.analyzer.window) {
        SPWorkspace *browser = app.current ?: [app open:parent.representedURL tab:NO state:nil];
        [browser.window makeKeyAndOrderFront:nil];
    }
    [app submit:changes title:@"Move Duplicates to Trash"];
}

- (void)showResults:(SPDuplicateScan *)scan {
    [self.spinner stopAnimation:nil];
    self.close.title = @"Done";
    NSString *unread = scan.skipped ? [NSString stringWithFormat:@"  ·  %@ unread", number(scan.skipped)] : @"";
    if (scan.error || !scan.groups.count) {
        self.summary.stringValue = scan.error.localizedDescription ?: @"No matching files found.";
        self.status.stringValue = [NSString stringWithFormat:@"%@ items checked%@", number(scan.visited), unread];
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
        for (SPNode *copy in group.copies) {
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

- (void)begin:(NSURL *)folder hidden:(BOOL)hidden parent:(NSWindow *)parent {
    self.panel = [[SPInspectionPanel alloc]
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
    self.summary = label(@"Reading folders…", 12, YES);
    self.status = label(@"Comparing…", 12, YES);
    SPInspectionTable *table = [SPInspectionTable new];
    __weak SPDuplicateReview *source = self;
    table.fileAt = ^SPNode *(NSInteger row, NSString *) {
        return source.rows[row].file;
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
    NSProgress *task = self.task = [NSProgress discreteProgressWithTotalUnitCount:1];
    [parent beginSheet:self.panel
        completionHandler:^(NSModalResponse result) {
            [task cancel];
            self.panel = nil;
            if (result == NSModalResponseOK) [self commit:parent];
        }];
    __weak SPDuplicateReview *weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SPDuplicateScan *scan = [SPDuplicateScan new];
        [scan scan:folder
            hidden:hidden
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

@implementation SPApplication (StorageReview)
- (void)reviewDuplicates:(NSURL *)folder hidden:(BOOL)hidden parent:(NSWindow *)parent {
    if (!folder.isFileURL || parent.attachedSheet) return;
    [[SPDuplicateReview new] begin:folder hidden:hidden parent:parent];
}
@end
