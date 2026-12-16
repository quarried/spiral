#import "files/match.hpp"
#import "browser/archives.hpp"
#import "browser/artwork.hpp"
#import "browser/utility.hpp"

@interface SPArchiveView : SPUtilityController <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property SPNode *archive;
@property NSString *revision;
@property SPUtilityList *list;
@property NSArray<NSString *> *names, *visible;
@property NSSearchField *search;
@property NSTextField *summary, *message;
@property NSButton *extract, *here, *selected;
@property NSUInteger generation;
@end

@implementation SPArchiveView
- (instancetype)initWithArchive:(SPNode *)item pane:(SPPane *)pane {
    if (!(self = [super initWithTitle:item.name size:NSMakeSize(586, 420) minimum:NSMakeSize(444, 232)]))
        return nil;
    self.archive = item;
    self.window.representedURL = item.url;
    SPFileIcon *icon = [SPFileIcon new];
    icon.files = @[ item ];
    icon.pane = pane;
    icon.image = typeIcon(item, 32);
    icon.toolTip = item.url.path;
    [icon setAccessibilityLabel:item.name];
    [icon.widthAnchor constraintEqualToConstant:32].active = YES;
    [icon.heightAnchor constraintEqualToConstant:32].active = YES;
    self.summary = label(@"Reading archive…", 11, YES);
    self.search = [NSSearchField new];
    self.search.placeholderString = @"Filter paths";
    self.search.delegate = self;
    self.search.enabled = NO;
    [self.search.widthAnchor constraintEqualToConstant:168].active = YES;
    NSStackView *header =
        stack(@[ icon, stack(@[ label(item.name, 13), self.summary ], YES, 2), self.search ], NO, 10);
    SPUtilityList *list = [SPUtilityList new];
    self.list = list;
    [list column:@"name" title:@"Name" width:292];
    [list column:@"folder" title:@"Folder" width:232];
    list.dataSource = self;
    list.delegate = self;
    [list setAccessibilityLabel:@"Archive contents"];
    __weak SPArchiveView *weak = self;
    list.openRows = ^{
        [weak extractSelection:nil];
    };
    list.copyRows = ^{
        [weak copyPaths:nil];
    };
    list.selectionMenu = ^{
        return [weak menu];
    };
    NSView *center = [NSView new];
    pin(scroller(list), center);
    self.message = [NSTextField wrappingLabelWithString:@"Reading archive…"];
    self.message.alignment = NSTextAlignmentCenter;
    self.message.textColor = NSColor.secondaryLabelColor;
    self.message.maximumNumberOfLines = 4;
    self.message.translatesAutoresizingMaskIntoConstraints = NO;
    [center addSubview:self.message];
    [NSLayoutConstraint activateConstraints:@[
        [self.message.centerXAnchor constraintEqualToAnchor:center.centerXAnchor],
        [self.message.centerYAnchor constraintEqualToAnchor:center.centerYAnchor],
        [self.message.widthAnchor constraintEqualToAnchor:center.widthAnchor constant:-40]
    ]];
    self.here = [NSButton buttonWithTitle:@"Extract Here" target:self action:@selector(extractAll:)];
    self.here.toolTip = @"Unpack the archive into a new folder beside the original.";
    self.extract = [NSButton buttonWithTitle:@"Extract All…" target:self action:@selector(extractAll:)];
    self.selected = [NSButton buttonWithTitle:@"Extract Selection…"
                                       target:self
                                       action:@selector(extractSelection:)];
    self.selected.toolTip =
        @"Choose where to save the selected files or folders. You can also drag them out of this window.";
    NSButton *other = iconButton(@"square.and.arrow.up", @"Open the archive with the system default app", self,
                                 @selector(openDefault:));
    NSStackView *actions = stack(@[ other, [NSView new], self.here, self.extract, self.selected ], NO, 8);
    NSStackView *body = stack(@[ header, center, actions ], YES, 10, 14);
    body.edgeInsets = NSEdgeInsetsMake(12, 14, 14, 14);
    pin(body, self.window.contentView);
    self.window.initialFirstResponder = list;
    self.selected.enabled = self.here.enabled = self.extract.enabled = NO;
    return self;
}
- (void)loadEntries {
    self.progress = [NSProgress progressWithTotalUnitCount:-1];
    NSProgress *progress = self.progress;
    SPNode *archive = self.archive;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSString *revision = fileRevision(archive.url);
        NSArray *names = archiveContents(archive, progress, &error);
        if (progress.cancelled) return;
        BOOL changed = ![revision isEqual:fileRevision(archive.url)];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled) return;
            self.revision = revision;
            self.here.enabled = !changed && !archive.readOnly;
            self.extract.enabled = !changed;
            if (!names || changed) {
                self.summary.stringValue = @"Preview unavailable";
                self.message.stringValue = changed ? @"The archive changed. Reopen it to refresh." : error.localizedDescription ?: @"Unable to read the archive.";
                self.message.toolTip = self.message.stringValue;
                return;
            }
            self.names = names;
            self.search.enabled = names.count > 0;
            [self displayNames:names];
        });
    });
}
- (void)displayNames:(NSArray *)names {
    self.visible = names;
    [self.list deselectAll:nil];
    [self.list reloadData];
    if (names.count) [self.list scrollRowToVisible:0];
    self.message.stringValue = self.names.count ? @"No matching paths" : @"The archive is empty.";
    self.message.hidden = names.count > 0;
    [self updateSummary];
}
- (void)controlTextDidChange:(NSNotification *)note {
    NSString *filter = self.search.stringValue;
    NSUInteger generation = ++self.generation;
    NSArray *all = self.names;
    if (!filter.length) return [self displayNames:all];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *matches = [NSMutableArray new];
        SPNameSearch *search = [[SPNameSearch alloc] initWithText:filter];
        for (NSString *path in all) {
            if (generation != self.generation) return;
            if ([search accept:path name:path.lastPathComponent] || [search accept:path name:path])
                [matches addObject:path];
        }
        [search rank:matches];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation == self.generation) [self displayNames:matches];
        });
    });
}
- (void)tableViewSelectionDidChange:(NSNotification *)note {
    [self updateSummary];
}
- (void)updateSummary {
    NSUInteger count = self.list.numberOfSelectedRows;
    self.selected.enabled = count > 0;
    NSString *amount =
        self.visible.count == self.names.count
            ? number(self.names.count)
            : [NSString stringWithFormat:@"%@ of %@", number(self.visible.count), number(self.names.count)];
    self.summary.stringValue =
        count ? [NSString stringWithFormat:@"%@ selected  ·  %@ items", number(count), amount]
              : [NSString stringWithFormat:@"%@ %@  ·  %@", amount, self.names.count == 1 ? @"item" : @"items",
                                           sizeText(self.archive.size.unsignedLongLongValue)];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.visible.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    NSString *path = self.visible[row];
    if ([column.identifier isEqual:@"folder"]) {
        NSString *parent = path.stringByDeletingLastPathComponent;
        NSTextField *text = label(parent.length ? parent : @"—", 12, YES);
        text.toolTip = path;
        return centeredCell(text);
    }
    SPNode *node = [SPNode new];
    node.name = path.lastPathComponent;
    node.folder = [path hasSuffix:@"/"];
    NSImageView *icon = [NSImageView imageViewWithImage:typeIcon(node, 18)];
    [icon.widthAnchor constraintEqualToConstant:18].active = YES;
    [icon.heightAnchor constraintEqualToConstant:18].active = YES;
    NSView *cell = stack(@[ icon, label(node.name, 13) ], NO, 6);
    cell.toolTip = path;
    return centeredCell(cell);
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || (NSUInteger)row >= self.visible.count) return nil;
    NSString *member = self.visible[row], *path = archiveMemberPath(member), *revision = self.revision;
    SPNode *archive = self.archive;
    if (!path || !revision) return nil;
    return promisedFile(path.lastPathComponent, [member hasSuffix:@"/"], ^NSError *(NSURL *url) {
        SPChange *change = [SPChange action:SPExtract node:archive to:url];
        change.sourceRevision = revision;
        change.archiveMember = member;
        NSError *error = nil;
        return [change processArchive:&error] ? nil : error ?: posixError(EIO);
    });
}
- (NSArray *)selection {
    return [self.visible objectsAtIndexes:self.list.selectedRowIndexes];
}
- (void)extractSelection:(id)sender {
    NSArray *selection = self.selection;
    if (!selection.count) return;
    chooseDestination(self.window, self.archive.url.URLByDeletingLastPathComponent, @"Extract", ^(NSURL *folder) {
        extractArchives(@[ self.archive ], folder, selection, self.revision, self.window);
    });
}
- (void)extractAll:(id)sender {
    if (sender == self.here || [[sender identifier] isEqual:@"extract"])
        extractArchives(@[ self.archive ], nil, nil, self.revision, self.window);
    else
        chooseDestination(self.window, self.archive.url.URLByDeletingLastPathComponent, @"Extract",
                          ^(NSURL *folder) {
                              extractArchives(@[ self.archive ], folder, nil, self.revision, self.window);
                          });
}
- (void)copyPaths:(id)sender {
    copyText([self.selection componentsJoinedByString:@"\n"]);
}
- (void)openDefault:(id)sender {
    [desktop() openURL:self.archive.url];
}
- (NSMenu *)menu {
    NSMenu *menu = [NSMenu new];
    if (self.list.numberOfSelectedRows) {
        addAction(menu, @"extractSelection", @"Extract Selection…", @"archivebox", @selector(extractSelection:),
                  self);
        addAction(menu, @"copy", @"Copy Paths", @"doc.on.doc", @selector(copyPaths:), self).keyEquivalent = @"c";
        if (self.extract.enabled) [menu addItem:NSMenuItem.separatorItem];
    }
    if (self.here.enabled)
        addAction(menu, @"extract", @"Extract Here", @"archivebox", @selector(extractAll:), self);
    if (self.extract.enabled)
        addAction(menu, @"extractTo", @"Extract All To…", @"folder", @selector(extractAll:), self);
    return menu;
}
@end

void showArchive(SPPane *pane, SPNode *item) {
    for (NSWindowController *controller in spiralApp().utilities)
        if ([controller isKindOfClass:SPArchiveView.class] &&
            [((SPArchiveView *)controller).archive.url.path isEqual:item.url.path] &&
            [((SPArchiveView *)controller).archive.identity isEqual:item.identity]) {
            [controller.window makeKeyAndOrderFront:nil];
            return;
        }
    SPArchiveView *view = [[SPArchiveView alloc] initWithArchive:item pane:pane];
    [view present];
    [view loadEntries];
}
