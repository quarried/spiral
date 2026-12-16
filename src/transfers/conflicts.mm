#import "browser/inspection.hpp"

@interface SPConflictSheet : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property NSPanel *panel;
@property NSTableView *table;
@property NSArray<SPIncoming *> *conflicts, *plan;
@property NSButton *commit;
@property NSTextField *summary;
@property BOOL move;
@end

static NSString *describeItem(SPNode *node) {
    if (!node) return @"Another incoming item has this name.";
    return [NSString
        stringWithFormat:@"%@  ·  %@",
                         node.folder || node.package ? node.kind : sizeText(node.size.unsignedLongLongValue),
                         dateText(node.modified)];
}

@implementation SPConflictSheet
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || row >= [self numberOfRowsInTableView:table]) return nil;
    NSInteger column = table.clickedColumn;
    NSString *key = column >= 0 ? table.tableColumns[column].identifier : nil;
    return fileWriter(((SPInspectionTable *)table).fileAt(row, key));
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.conflicts.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPIncoming *entry = self.conflicts[row];
    if ([column.identifier isEqual:@"decision"]) {
        NSPopUpButton *choice = [NSPopUpButton new];
        [choice addItemsWithTitles:@[ @"Keep Both", @"Skip", @"Replace" ]];
        choice.autoenablesItems = NO;
        [choice itemAtIndex:SPReplaceItem].enabled = entry.replace != nil;
        [choice selectItemAtIndex:entry.decision];
        choice.tag = row;
        choice.target = self;
        choice.action = @selector(decide:);
        [choice setAccessibilityLabel:[@"Conflict for " stringByAppendingString:entry.item.name]];
        choice.toolTip = entry.replace ? @"Replace moves the previous file to Trash."
                                       : @"Folders, links and identical items are kept or skipped.";
        return choice;
    }
    BOOL input = [column.identifier isEqual:@"incoming"];
    NSString *name = input ? entry.item.name : entry.existing.name ?: leaf(entry.keep.destination);
    NSTextField *title = label(name, 13);
    NSTextField *details = label(describeItem(input ? entry.item : entry.existing), 11, YES);
    NSView *view = stack(@[ title, details ], YES, 2);
    view.toolTip = input ? entry.item.url.path : entry.existing.url.path ?: entry.keep.destination.path;
    return view;
}
- (void)decide:(NSPopUpButton *)sender {
    SPIncoming *item = self.conflicts[sender.tag];
    item.decision = (SPDecision)sender.indexOfSelectedItem;
    [self update];
}
- (void)applyAll:(NSPopUpButton *)sender {
    NSInteger index = sender.indexOfSelectedItem;
    if (index <= 0) return;
    for (SPIncoming *entry in self.conflicts) {
        if (index == 3 && !entry.replace) continue;
        entry.decision = (SPDecision)(index - 1);
    }
    [sender selectItemAtIndex:0];
    [self.table reloadData];
    [self update];
}
- (void)update {
    NSUInteger replace = 0, skipped = 0;
    for (SPIncoming *item in self.conflicts) {
        if (item.decision == SPReplaceItem) ++replace;
        if (item.decision == SPSkipItem) ++skipped;
    }
    self.commit.enabled = skipped < self.plan.count;
    self.commit.hasDestructiveAction = !!replace;
    self.commit.title = replace ? @"Replace & Continue" : self.move ? @"Move" : @"Copy";
    self.commit.keyEquivalent = replace ? @"" : @"\r";
    if (self.conflicts.count == 1 && self.conflicts.firstObject.decision == SPKeepBoth) {
        self.summary.stringValue = [NSString stringWithFormat:@"The incoming item will be named “%@”.",
                                                              leaf(self.conflicts.firstObject.keep.destination)];
        return;
    }
    self.summary.stringValue =
        replace ? [NSString stringWithFormat:@"%@ existing %@ will move to Trash.", number(replace),
                                             replace == 1 ? @"file" : @"files"]
                : [NSString stringWithFormat:@"%@ of %@ selected. Keep Both gives incoming items unique names.",
                                             number(self.plan.count - skipped), number(self.plan.count)];
}
- (void)finish:(NSButton *)sender {
    [self.panel.sheetParent endSheet:self.panel returnCode:sender.tag];
}
- (void)show:(SPWorkspace *)host
           to:(NSURL *)destination
         move:(BOOL)move
         plan:(NSArray<SPIncoming *> *)plan
    conflicts:(NSArray<SPIncoming *> *)conflicts
        merge:(dispatch_block_t)merge {
    self.plan = plan;
    self.conflicts = conflicts;
    self.move = move;
    self.panel = [[SPInspectionPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 642, 197 + MIN(5, self.conflicts.count) * 47)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.panel.titlebarAppearsTransparent = YES;
    self.panel.titleVisibility = NSWindowTitleHidden;
    self.panel.title = @"Resolve Conflicts";
    NSTextField *title =
        label([NSString stringWithFormat:@"%@ %@ in “%@”", number(conflicts.count),
                                         conflicts.count == 1 ? @"name conflict" : @"name conflicts",
                                         titleFor(destination)],
              16);
    title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    title.toolTip = destination.path;
    [title setContentHuggingPriority:160 forOrientation:NSLayoutConstraintOrientationHorizontal];
    SPInspectionTable *table = [SPInspectionTable new];
    __weak SPConflictSheet *weak = self;
    table.fileAt = ^SPNode *(NSInteger row, NSString *key) {
        SPIncoming *entry = weak.conflicts[row];
        return [key isEqual:@"current"] ? entry.existing : [key isEqual:@"decision"] ? nil : entry.item;
    };
    self.table = table;
    self.table.style = NSTableViewStyleInset;
    self.table.rowHeight = 45;
    self.table.allowsColumnReordering = NO;
    self.table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    for (NSString *key in @[ @"incoming", @"current", @"decision" ]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
        column.title = [key isEqual:@"decision"]  ? @"Action"
                       : [key isEqual:@"current"] ? @"Destination"
                                                  : @"Incoming";
        column.width = [key isEqual:@"decision"] ? 118 : 195;
        [self.table addTableColumn:column];
    }
    self.table.dataSource = self;
    self.table.delegate = self;
    [self.table setAccessibilityLabel:@"Conflicting files"];
    NSPopUpButton *all = [NSPopUpButton new];
    [all addItemsWithTitles:@[ @"Apply to All", @"Keep Both", @"Skip", @"Replace Files" ]];
    all.hidden = self.conflicts.count < 2;
    all.target = self;
    all.action = @selector(applyAll:);
    self.summary = label(@"", 12, YES);
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(finish:)];
    cancel.tag = NSModalResponseCancel;
    cancel.keyEquivalent = @"\e";
    NSButton *folders = [NSButton buttonWithTitle:@"Merge Folders…" target:self action:@selector(finish:)];
    folders.tag = NSModalResponseContinue;
    folders.toolTip = @"Review the contents together and copy new items into matching folders.";
    folders.hidden = !merge;
    self.commit = [NSButton buttonWithTitle:@"Continue" target:self action:@selector(finish:)];
    self.commit.tag = NSModalResponseOK;
    NSStackView *content = stack(
        @[
            stack(@[ title, all ]), scroller(self.table), self.summary,
            stack(@[ folders, [NSView new], cancel, self.commit ])
        ],
        YES, 14, 18);
    content.edgeInsets = NSEdgeInsetsMake(20, 18, 16, 18);
    pin(content, self.panel.contentView);
    [self.table reloadData];
    [self update];
    [host.window beginSheet:self.panel
          completionHandler:^(NSModalResponse response) {
              self.panel = nil;
              if (response == NSModalResponseContinue && merge) {
                  merge();
                  return;
              }
              if (response != NSModalResponseOK) return;
              NSMutableArray *changes = [NSMutableArray new];
              for (SPIncoming *entry in plan)
                  if (entry.chosenChange) [changes addObject:entry.chosenChange];
              [spiralApp() submit:changes title:move ? @"Move" : @"Copy"];
          }];
}
@end

@implementation SPWorkspace (Transfers)
- (void)transfer:(NSArray<SPNode *> *)items to:(NSURL *)destination move:(BOOL)move {
    [self prepareTransfer:items external:nil to:destination move:move merge:NO];
}
- (void)transferURLs:(NSArray<NSURL *> *)urls to:(NSURL *)destination move:(BOOL)move {
    [self prepareTransfer:nil external:urls to:destination move:move merge:NO];
}
- (void)prepareTransfer:(NSArray<SPNode *> *)selected
               external:(NSArray<NSURL *> *)external
                     to:(NSURL *)destination
                   move:(BOOL)move
                  merge:(BOOL)merge {
    if (!destination || (!selected.count && !external.count)) return;
    __weak SPWorkspace *weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *problem = nil;
        NSArray *items = selected ?: readItems(external, &problem);
        NSArray<SPIncoming *> *plan = problem ? nil : planTransfer(items, destination, move, merge, &problem);
        NSMutableArray *conflicts = [NSMutableArray new], *changes = [NSMutableArray new];
        BOOL folders = NO;
        for (SPIncoming *entry in plan) {
            if (entry.conflict) [conflicts addObject:entry];
            if (entry.mergeable) folders = YES;
            [changes addObject:entry.keep];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            SPWorkspace *host = weak;
            if (!host || ![spiralApp().windows containsObject:host]) return;
            if (problem || !changes.count) {
                [host alert:problem ? @"Couldn’t prepare transfer" : @"Nothing to transfer"
                     detail:problem
                                ?: (move ? @"These items are already in this folder."
                                         : @"There are no new items in these folders.")];
                return;
            }
            if (conflicts.count) {
                dispatch_block_t combine = nil;
                if (folders && !merge)
                    combine = ^{
                        [host prepareTransfer:items external:nil to:destination move:NO merge:YES];
                    };
                [[SPConflictSheet new] show:host
                                         to:destination
                                       move:move
                                       plan:plan
                                  conflicts:conflicts
                                      merge:combine];
                return;
            }
            if (move || merge) {
                NSAlert *alert = [NSAlert new];
                NSString *verb = move ? @"Move" : @"Merge";
                alert.messageText =
                    [NSString stringWithFormat:@"%@ %@ %@ into “%@”?", verb, number(plan.count),
                                               plan.count == 1 ? @"item" : @"items", titleFor(destination)];
                alert.informativeText = destination.path;
                [alert addButtonWithTitle:verb];
                [alert addButtonWithTitle:@"Cancel"];
                [alert beginSheetModalForWindow:host.window
                              completionHandler:^(NSModalResponse response) {
                                  if (response == NSAlertFirstButtonReturn)
                                      [spiralApp() submit:changes title:verb];
                              }];
            } else
                [spiralApp() submit:changes title:@"Copy"];
        });
    });
}
@end
