#import "browser/artwork.hpp"
#import "browser/utility.hpp"
#import "files/compare.hpp"

@interface SPFolderComparison : SPUtilityController <NSTableViewDataSource, NSTableViewDelegate>
@property SPUtilityList *list;
@property NSTextField *summary, *message;
@property NSButton *apply, *hidden, *refresh;
@property NSSegmentedControl *method;
@property NSPopUpButton *choose;
@property NSArray<NSButton *> *names;
@property NSArray<SPFileIcon *> *icons;
@property NSArray<NSURL *> *roots;
@property SPComparison *result;
@property NSUInteger checked, replacing;
@end

@implementation SPFolderComparison
- (instancetype)initWithSource:(NSURL *)source destination:(NSURL *)target hidden:(BOOL)hidden {
    if (!(self = [super initWithTitle:@"Compare & Update Folders"
                                 size:NSMakeSize(778, 506)
                              minimum:NSMakeSize(650, 314)]))
        return nil;
    self.roots = @[ source, target ];
    NSStackView * (^location)(NSInteger) = ^(NSInteger index) {
        SPFileIcon *icon = [SPFileIcon new];
        icon.inspect = YES;
        [icon.widthAnchor constraintEqualToConstant:28].active = YES;
        [icon.heightAnchor constraintEqualToConstant:28].active = YES;
        NSButton *name = [NSButton buttonWithTitle:@"" target:self action:@selector(chooseFolder:)];
        name.bordered = NO;
        name.tag = index;
        name.alignment = NSTextAlignmentLeft;
        name.cell.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [name setContentCompressionResistancePriority:231 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [name setContentHuggingPriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
        self.names = [(self.names ?: @[]) arrayByAddingObject:name];
        self.icons = [(self.icons ?: @[]) arrayByAddingObject:icon];
        return stack(@[ icon, stack(@[ label(index ? @"Destination" : @"Source", 11, YES), name ], YES, 0) ], NO,
                     9);
    };
    NSStackView *sourceView = location(0), *targetView = location(1);
    NSButton *swap = iconButton(@"arrow.right", @"Reverse direction and compare again", self, @selector(reverse:));
    [swap.widthAnchor constraintEqualToConstant:22].active = YES;
    NSStackView *header = stack(@[ sourceView, swap, targetView ], NO, 18);
    [sourceView.widthAnchor constraintEqualToAnchor:targetView.widthAnchor].active = YES;
    self.method = [NSSegmentedControl segmentedControlWithLabels:@[ @"Size & Date", @"Contents" ]
                                                    trackingMode:NSSegmentSwitchTrackingSelectOne
                                                          target:self
                                                          action:@selector(compare:)];
    self.method.selectedSegment = 0;
    [self.method setToolTip:@"Compare file sizes and modification dates" forSegment:0];
    [self.method setToolTip:@"Read and compare file data and resource forks" forSegment:1];
    [self.method setAccessibilityLabel:@"Comparison method"];
    self.hidden = [NSButton checkboxWithTitle:@"Include hidden items" target:self action:@selector(compare:)];
    self.hidden.state = hidden;
    self.choose = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    [self.choose addItemsWithTitles:@[
        @"Check", @"New Files and Newer", @"New Files Only", @"All Available Changes", @"None"
    ]];
    self.choose.target = self;
    self.choose.action = @selector(selectChanges:);
    self.choose.toolTip = @"Choose which changes to apply.";
    self.refresh = iconButton(@"arrow.clockwise", @"Compare again", self, @selector(compare:));
    NSStackView *options = stack(@[ self.method, self.hidden, [NSView new], self.choose, self.refresh ], NO, 12);
    SPUtilityList *list = self.list = [SPUtilityList new];
    [list setAccessibilityLabel:@"Differences between folders"];
    [list column:@"name" title:@"Item" width:255];
    [list column:@"status" title:@"Comparison" width:160];
    [list column:@"source" title:@"Source" width:154];
    [list column:@"destination" title:@"Destination" width:154];
    list.rowHeight = 39;
    list.delegate = self;
    list.dataSource = self;
    __weak SPFolderComparison *weak = self;
    list.selectionMenu = ^{
        return [weak menu];
    };
    list.copyRows = ^{
        [weak copyRows:nil];
    };
    list.openRows = ^{
        [weak toggleSelection:nil];
    };
    list.previewRows = ^{
        [weak preview:nil];
    };
    NSView *contents = [NSView new];
    pin(scroller(list), contents);
    self.message = [NSTextField wrappingLabelWithString:@""];
    self.message.textColor = NSColor.secondaryLabelColor;
    self.message.alignment = NSTextAlignmentCenter;
    self.message.translatesAutoresizingMaskIntoConstraints = NO;
    [contents addSubview:self.message];
    [NSLayoutConstraint activateConstraints:@[
        [self.message.centerXAnchor constraintEqualToAnchor:contents.centerXAnchor],
        [self.message.centerYAnchor constraintEqualToAnchor:contents.centerYAnchor],
        [self.message.widthAnchor constraintEqualToAnchor:contents.widthAnchor constant:-40]
    ]];
    self.summary = label(@"", 12, YES);
    self.apply = [NSButton buttonWithTitle:@"Review Update…" target:self action:@selector(review:)];
    NSStackView *actions = stack(@[ self.summary, [NSView new], self.apply ], NO, 8);
    NSStackView *body = stack(@[ header, options, contents, actions ], YES, 10, 16);
    body.edgeInsets = NSEdgeInsetsMake(12, 16, 14, 16);
    pin(body, self.window.contentView);
    self.window.initialFirstResponder = list;
    return self;
}
- (void)chooseFolder:(NSButton *)sender {
    NSInteger index = sender.tag;
    chooseDestination(self.window, self.roots[index], @"Choose", ^(NSURL *url) {
        NSMutableArray *roots = self.roots.mutableCopy;
        roots[index] = url;
        self.roots = roots;
        [self compare:nil];
    });
}
- (void)reverse:(id)sender {
    self.roots = @[ self.roots[1], self.roots[0] ];
    [self compare:nil];
}
- (void)compare:(id)sender {
    [self.progress cancel];
    if (sender == self.refresh && self.progress) {
        self.message.stringValue = @"Comparison stopped";
        self.summary.stringValue = @"";
        self.progress = nil;
        [self updateRefresh];
        return;
    }
    self.progress = [NSProgress progressWithTotalUnitCount:-1];
    [self updateRefresh];
    self.result = nil;
    self.choose.enabled = self.apply.enabled = NO;
    [self.list reloadData];
    self.message.stringValue = @"Comparing folders…";
    self.message.hidden = NO;
    self.summary.stringValue = @"";
    NSArray<NSURL *> *roots = self.roots;
    for (NSInteger i : {0, 1}) {
        self.names[i].title = roots[i].path.stringByAbbreviatingWithTildeInPath;
        self.names[i].toolTip = i ? @"Choose a destination folder" : @"Choose a source folder";
        [self.icons[i] showFolder:roots[i] size:28];
    }
    NSProgress *progress = self.progress;
    BOOL bytes = self.method.selectedSegment == 1;
    BOOL hidden = self.hidden.state == NSControlStateValueOn;
    [self showProgress:progress];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        SPComparison *result = [SPComparison compare:roots[0]
                                                  to:roots[1]
                                            contents:bytes
                                              hidden:hidden
                                            progress:progress
                                               error:&error];
        if (progress.cancelled) return;
        NSUInteger checked = 0, replacing = 0;
        for (SPDifference *entry in result.differences) {
            if (entry.checked) {
                ++checked;
                if (entry.proposal.replaceRevision) ++replacing;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled || self.progress != progress) return;
            self.progress = nil;
            [self updateRefresh];
            self.result = result;
            self.checked = checked;
            self.replacing = replacing;
            [self.list reloadData];
            self.message.hidden = result.differences.count > 0;
            self.message.stringValue = error.localizedDescription ?: @"The compared files match.";
            self.choose.enabled = result.differences.count > 0;
            [self updateSummary];
        });
    });
}
- (void)showProgress:(NSProgress *)progress {
    if (progress != self.progress || progress.cancelled) return;
    if (progress.completedUnitCount > 0)
        self.summary.stringValue = [number(progress.completedUnitCount) stringByAppendingString:@" compared"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        [self showProgress:progress];
    });
}
- (void)updateRefresh {
    self.refresh.image = symbol(self.progress ? @"stop.circle" : @"arrow.clockwise");
    self.refresh.toolTip = self.progress ? @"Stop comparing" : @"Compare again";
    [self.refresh setAccessibilityLabel:self.refresh.toolTip];
}
- (void)updateSummary {
    self.apply.enabled = self.result && self.checked > 0;
    self.summary.stringValue =
        !self.result
            ? @""
            : [NSString stringWithFormat:@"%@ matched  ·  %@ differences  ·  %@ checked  ·  %@ replacements",
                                         number(self.result.matched), number(self.result.differences.count),
                                         number(self.checked), number(self.replacing)];
    self.summary.toolTip =
        @"New folders copy in full. Links, packages, unavailable files and conflicting types are left alone.";
}
- (void)check:(SPDifference *)entry enabled:(BOOL)value {
    if (!entry.proposal || entry.checked == value) return;
    entry.checked = value;
    self.checked += value ? 1 : -1;
    if (entry.proposal.replaceRevision) self.replacing += value ? 1 : -1;
}
- (void)checkButton:(NSButton *)button {
    if ((NSUInteger)button.tag >= self.result.differences.count) return;
    [self check:self.result.differences[button.tag] enabled:button.state == NSControlStateValueOn];
    [self updateSummary];
}
- (void)selectChanges:(NSPopUpButton *)sender {
    NSInteger mode = sender.indexOfSelectedItem;
    for (SPDifference *entry in self.result.differences) {
        BOOL missing = entry.kind == SPNewItem && !entry.source.folder;
        BOOL on = mode == 1 ? missing || entry.kind == SPSourceNewer : mode == 2 ? missing : mode == 3;
        [self check:entry enabled:on];
    }
    [self.list reloadData];
    [self updateSummary];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.result.differences.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPDifference *item = self.result.differences[row];
    NSString *key = column.identifier;
    if ([key isEqual:@"name"]) {
        SPNode *node = item.source ?: item.destination;
        NSButton *check = [NSButton checkboxWithTitle:@"" target:self action:@selector(checkButton:)];
        [check.widthAnchor constraintEqualToConstant:18].active = YES;
        check.enabled = item.proposal != nil;
        check.state = item.checked;
        check.tag = row;
        check.toolTip = item.proposal ? @"Include in the update" : item.note;
        [check setAccessibilityLabel:[@"Copy " stringByAppendingString:item.path]];
        NSImageView *icon = [NSImageView imageViewWithImage:typeIcon(node, 20)];
        [icon.widthAnchor constraintEqualToConstant:20].active = YES;
        NSString *path = item.path.stringByDeletingLastPathComponent;
        NSTextField *name = label(node.name, 13);
        NSView *cell =
            stack(@[ check, icon, path.length ? (NSView *)stack(@[ name, label(path, 11, YES) ], YES, 1) : name ],
                  NO, 6);
        cell.toolTip = item.path;
        return centeredCell(cell);
    }
    if ([key isEqual:@"status"]) {
        NSTextField *value = label(item.note, 12, !item.proposal);
        value.toolTip = item.note;
        return centeredCell(value);
    }
    SPNode *file = [key isEqual:@"source"] ? item.source : item.destination;
    if (!file) return centeredCell(label(@"—", 12, YES));
    NSView *cell = stack(
        @[
            label(file.folder ? @"Folder" : sizeText(file.size.unsignedLongLongValue), 12),
            label(dateText(file.modified), 11, YES)
        ],
        YES, 1);
    cell.toolTip = file.url.path;
    return centeredCell(cell);
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    SPDifference *item = self.result.differences[row];
    return fileWriter(item.source ?: item.destination);
}
- (NSArray<SPDifference *> *)selection {
    return [self.result.differences objectsAtIndexes:self.list.selectedRowIndexes];
}
- (void)copyRows:(id)sender {
    copyText([[self.selection valueForKey:@"path"] componentsJoinedByString:@"\n"]);
}
- (void)preview:(id)sender {
    NSMutableArray *items = [NSMutableArray new];
    for (SPDifference *entry in self.selection) {
        if (entry.source) [items addObject:entry.source];
        if (entry.destination) [items addObject:entry.destination];
    }
    if (items.count) [(SPInspectionPanel *)self.window previewFiles:items];
}
- (void)toggleSelection:(id)sender {
    NSArray<SPDifference *> *selection = self.selection;
    for (SPDifference *entry in selection) [self check:entry enabled:!entry.checked];
    [self.list reloadDataForRowIndexes:self.list.selectedRowIndexes
                         columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    [self updateSummary];
}
- (NSMenu *)menu {
    NSMenu *menu = [NSMenu new];
    NSArray<SPDifference *> *selection = self.selection;
    if (selection.count) {
        addAction(menu, @"preview", @"Quick Look Both Sides", @"eye", @selector(preview:), self);
        if (selection.count == 1) {
            SPDifference *entry = selection.firstObject;
            for (SPNode *item : {entry.source, entry.destination}) {
                if (!item) continue;
                SPFileContext *context = [SPFileContext items:@[ item ]
                                                    directory:item.url.URLByDeletingLastPathComponent
                                                         pane:nil];
                context.inspectionWindow = self.window;
                addSubmenu(menu, item == entry.source ? @"Source" : @"Destination", @"doc", context.menu);
            }
        }
        addAction(menu, @"relativePaths", @"Copy Relative Paths", @"doc.on.doc", @selector(copyRows:), self);
        if (selection.count > 1 || selection.firstObject.proposal)
            addAction(menu, @"toggle", @"Toggle Checkmarks", @"checkmark.square", @selector(toggleSelection:),
                      self);
        [menu addItem:NSMenuItem.separatorItem];
    }
    addAction(menu, @"refresh", @"Compare Again", @"arrow.clockwise", @selector(compare:), self);
    return menu;
}
- (void)review:(id)sender {
    NSArray<SPChange *> *changes = self.result.changes;
    if (!changes.count) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText =
        [NSString stringWithFormat:@"Copy %@ to “%@”?",
                                   changes.count == 1 ? @"one item"
                                                      : [number(changes.count) stringByAppendingString:@" items"],
                                   titleFor(self.roots[1])];
    NSMutableArray *messages = [NSMutableArray arrayWithObject:self.roots[1].path];
    if (self.replacing)
        [messages addObject:[NSString stringWithFormat:@"%@ existing %@ will move to Trash before replacement.",
                                                       number(self.replacing),
                                                       self.replacing == 1 ? @"file" : @"files"]];
    for (SPDifference *entry in self.result.differences)
        if (entry.checked && entry.source.folder) {
            [messages addObject:@"Checked folders include all contents, including hidden items."];
            break;
        }
    [messages addObject:@"Files found only at the destination stay in place."];
    alert.informativeText = [messages componentsJoinedByString:@"\n\n"];
    [alert addButtonWithTitle:self.replacing ? @"Copy & Replace" : @"Copy"];
    [alert addButtonWithTitle:@"Cancel"];
    if (self.replacing) alert.buttons.firstObject.hasDestructiveAction = YES;
    [alert beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse result) {
                      if (result != NSAlertFirstButtonReturn) return;
                      [spiralApp() submit:changes title:@"Update Folders"];
                      [self.window close];
                  }];
}
@end

@implementation SPWorkspace (FolderComparison)
- (void)compareTree:(SPFileContext *)context {
    NSURL *source = context.items.firstObject.url ?: context.directory;
    NSURL *target = context.items.count == 2 ? context.items.lastObject.url : self.other.url;
    BOOL hidden = context.pane.hidden;
    auto present = ^(NSURL *folder) {
        SPFolderComparison *view = [[SPFolderComparison alloc] initWithSource:source
                                                                  destination:folder
                                                                       hidden:hidden];
        [view present];
        [view compare:nil];
    };
    if (!target || [source.path isEqual:target.path])
        chooseDestination(self.window, source.URLByDeletingLastPathComponent, @"Compare", present);
    else
        present(target);
}
@end
