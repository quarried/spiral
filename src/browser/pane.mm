#import "browser/file_views.hpp"
#import "files/reader.hpp"
#import "files/document.hpp"
#import "browser/inspection.hpp"
#import "browser/linked.hpp"
@interface SPPane ()
@property NSScrollView *rowsScroll, *iconsScroll;
@property SPColumn *parentList, *childList, *center;
@property NSInteger displayedMode;
@property CGFloat fittedWidth;
@property SPPreview *large;
@property NSTextField *message;
@property SPFolderReader *reader;
@property SPFolderWatch *watch;
@property NSTimer *delay;
@property BOOL updating, dirty, restoring;
@property NSUInteger loadNumber;
@property NSDictionary *pendingViewport;
@property NSData *mountedShare;
@property NSString *restoreNotice;
@property BOOL keepViewport;
@end

SPSelectionTraits::SPSelectionTraits(NSArray<SPNode *> *items) {
    for (SPNode *node in items) {
        if (node.readOnly) writable = false;
        if (node.link || node.readOnly || node.mount) taggable = false;
        if (node.mount || ((node.folder || !node.identity) && !canRelocate(node.url))) movable = false;
        if (!node.folder) folders = false;
        if (node.folder || node.package) files = false;
        if (node.alias || node.unavailable) checksum = false;
        if (!node.remote) remote = false;
        if (printable && !convertibleImage(node)) {
            images = false;
            printable = !node.folder && !node.package && !node.alias && !node.unavailable &&
                        [node.name.pathExtension.lowercaseString isEqual:@"pdf"];
        }
    }
    checksum &= files;
    movable &= writable;
}

@implementation SPPane {
    BOOL _hasTraits;
    SPSelectionTraits _traits;
}
- (void)setChosen:(NSArray<SPNode *> *)chosen {
    _chosen = chosen.copy;
    _hasTraits = NO;
}
- (SPSelectionTraits)selectionTraits {
    if (!_hasTraits) {
        _traits = SPSelectionTraits(self.chosen);
        _hasTraits = YES;
    }
    return _traits;
}
- (instancetype)initWithHost:(SPWorkspace *)host {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    self.host = host;
    self.past = [NSMutableArray new];
    self.future = [NSMutableArray new];
    self.query = @"";
    self.chosen = @[];
    self.mode = std::clamp<NSInteger>([prefs() integerForKey:@"View"], 0, 3);
    self.sortKey = @"name";
    self.density = std::clamp<NSInteger>([prefs() integerForKey:@"Density"], 0, 2);
    self.iconSize = std::clamp<NSInteger>([prefs() integerForKey:@"IconSize"], 40, 160);
    self.pinnedColumns = [NSMutableSet new];
    self.visibleColumns = [NSMutableSet new];
    self.ascending = YES;
    self.hidden = [prefs() boolForKey:@"Hidden"];
    self.recursive = [prefs() boolForKey:@"Recursive"];
    return self;
}
- (void)loadView {
    self.view = [NSView new];
    self.body = [NSView new];
    self.heading = label(@"", 12);
    self.heading.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    self.scope = [NSButton buttonWithTitle:@"Subfolders" target:self action:@selector(toggleScope:)];
    self.scope.bezelStyle = NSBezelStyleInline;
    self.scope.controlSize = NSControlSizeSmall;
    self.scope.toolTip = @"Switch between this folder and all its subfolders";
    self.clearFilter = iconButton(@"xmark.circle.fill", @"Clear search", self, @selector(clear:));
    self.folderIcon = [SPFileIcon new];
    self.folderIcon.pane = self;
    [self.folderIcon.widthAnchor constraintEqualToConstant:18].active = YES;
    [self.folderIcon.heightAnchor constraintEqualToConstant:18].active = YES;
    self.linkIndicator = iconButton(@"link", @"Unlink pane navigation", self.host, @selector(invoke:));
    self.linkIndicator.identifier = @"linked";
    self.linkIndicator.hidden = YES;
    self.banner =
        stack(@[ self.folderIcon, self.heading, [NSView new], self.linkIndicator, self.scope, self.clearFilter ]);
    self.banner.edgeInsets = NSEdgeInsetsMake(6, 12, 5, 12);
    [self.banner.heightAnchor constraintEqualToConstant:31].active = YES;

    self.path = [SPPathBar new];
    self.path.pane = self;
    self.path.pathStyle = NSPathStyleStandard;
    self.path.controlSize = NSControlSizeSmall;
    self.path.target = self;
    self.path.action = @selector(crumb:);
    self.path.toolTip = @"Click to open a folder, double-click to edit the path, or drag files to a folder";
    [self.path setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self.path setContentHuggingPriority:190 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.spinner = [NSProgressIndicator new];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.displayedWhenStopped = NO;
    self.summary = label(@"", 11, YES);
    self.summary.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    NSStackView *footer = stack(@[ self.path, self.spinner, self.summary ], NO, 10);
    footer.edgeInsets = NSEdgeInsetsMake(5, 10, 6, 14);
    [footer.heightAnchor constraintEqualToConstant:28].active = YES;
    NSBox *rule = [NSBox new];
    rule.boxType = NSBoxSeparator;
    pin(stack(@[ self.banner, self.body, rule, footer ], YES, 0), self.view, YES);

    SPTable *table = [[SPTable alloc] initWithFrame:NSMakeRect(0, 0, 700, 450)];
    table.pane = self;
    self.list = table;
    table.hierarchical = YES;
    table.style = NSTableViewStyleInset;
    table.allowsMultipleSelection = YES;
    table.allowsColumnReordering = YES;
    table.allowsColumnResizing = YES;
    table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    table.target = self;
    table.doubleAction = @selector(openRow:);
    table.allowsTypeSelect = YES;
    [table setAccessibilityLabel:@"Files"];
    NSArray *keys = [sortKeys() arrayByAddingObjectsFromArray:@[ @"tags", @"path" ]];
    NSArray *names = [sortNames() arrayByAddingObjectsFromArray:@[ @"Tags", @"Where" ]];
    int widths[] = {300, 170, 88, 138, 170, 170, 140, 320};
    for (NSUInteger i = 0; i < keys.count; ++i) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:keys[i]];
        c.title = names[i];
        c.minWidth = i == 0 ? 164 : 60;
        c.width = widths[i];
        NSNumber *saved = [prefs() objectForKey:[@"Column-" stringByAppendingString:keys[i]]];
        c.hidden = saved ? !saved.boolValue : i >= 4;
        if (!c.hidden) [self.visibleColumns addObject:keys[i]];
        if (i < sortKeys().count) c.sortDescriptorPrototype = [self descriptor:keys[i] ascending:i == 0 || i == 3];
        [table addTableColumn:c];
    }
    table.autosaveName = @"SpiralFiles";
    table.autosaveTableColumns = YES;
    // The saved configuration can reflect a narrow window. Keep explicit choices separately.
    [self adaptColumns];
    table.outlineTableColumn = [table tableColumnWithIdentifier:@"name"];
    [table showItems:@[]];
    table.headerView.menu = [spiralApp() menuWithKeys:@[
        @"column-modified", @"column-size", @"column-kind", @"column-created", @"column-added", @"column-tags",
        @"column-path"
    ]];
    self.rowsScroll = browserScroller(table, self);
    self.rowsScroll.hasHorizontalScroller = YES;
    SPGrid *grid = [SPGrid new];
    grid.pane = self;
    self.icons = grid;
    grid.collectionViewLayout = [NSCollectionViewFlowLayout new];
    grid.selectable = YES;
    grid.allowsMultipleSelection = YES;
    grid.backgroundColors = @[ NSColor.textBackgroundColor ];
    [grid registerClass:SPTile.class forItemWithIdentifier:@"file"];
    grid.dataSource = self;
    grid.delegate = self;
    grid.prefetchDataSource = grid;
    self.iconsScroll = browserScroller(grid, self);
    configureFileDrag(table, YES);
    configureFileDrag(grid, YES);
    self.message = label(@"", 14, YES);
    self.message.alignment = NSTextAlignmentCenter;
    self.message.maximumNumberOfLines = 3;
    self.message.usesSingleLineMode = NO;
    self.message.lineBreakMode = NSLineBreakByWordWrapping;
}
- (NSSortDescriptor *)descriptor:(NSString *)key ascending:(BOOL)ascending {
    return [NSSortDescriptor
        sortDescriptorWithKey:key
                    ascending:ascending
                     selector:[key isEqual:@"kind"] || [key isEqual:@"name"] ? @selector(localizedStandardCompare:)
                                                                             : @selector(compare:)];
}
- (SPColumn *)column {
    SPColumn *table = [SPColumn new];
    configureFileDrag(table, YES);
    table.style = NSTableViewStyleInset;
    table.headerView = nil;
    table.rowHeight = [@[ @22, @27, @35 ][self.density] doubleValue];
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    c.minWidth = 60;
    [table addTableColumn:c];
    [table showItems:@[]];
    table.target = self;
    table.action = @selector(columnClicked:);
    return table;
}
- (void)style {
    [self cancelRename];
    if (!self.isViewLoaded) [self view];
    self.displayedMode = self.mode;
    self.updating = YES;
    NSArray *selected = pathsOf(self.chosen);
    [self.large display:nil pane:nil];
    self.large.hidden = YES;
    [(SPGrid *)self.icons clearPrefetch];
    for (NSView *v in self.body.subviews.copy)
        if (v != self.large) [v removeFromSuperview];
    [self.rowsScroll removeFromSuperview];
    self.parentList = nil;
    self.childList = nil;
    if (self.mode != 1) [(SPTable *)self.list showItems:@[]];
    [self.iconsScroll removeFromSuperview];
    self.center = nil;
    self.list.usesAlternatingRowBackgroundColors = [prefs() boolForKey:@"Stripes"];
    self.list.rowHeight = [@[ @22, @27, @35 ][self.density] doubleValue];
    self.path.hidden = ![prefs() boolForKey:@"PathBar"];
    self.summary.hidden = ![prefs() boolForKey:@"StatusBar"];
    for (NSLayoutConstraint *c in self.iconsScroll.constraints)
        if (c.firstAttribute == NSLayoutAttributeHeight && c.constant == 124) c.active = NO;
    if (self.mode == 1) {
        pin(self.rowsScroll, self.body);
    } else if (self.mode == 2) {
        self.parentList = [self column];
        self.childList = [self column];
        SPColumn *center = self.center = [self column];
        center.pane = self;
        center.allowsMultipleSelection = YES;
        [self.parentList setAccessibilityLabel:@"Enclosing folder"];
        [center setAccessibilityLabel:@"Current folder"];
        [self.childList setAccessibilityLabel:@"Selected folder"];
        center.target = self;
        center.action = nil;
        center.doubleAction = @selector(openRow:);
        NSSplitView *columns = [[NSSplitView alloc] initWithFrame:NSMakeRect(0, 0, 902, 500)];
        columns.vertical = YES;
        columns.dividerStyle = NSSplitViewDividerStyleThin;
        for (SPColumn *column in @[ self.parentList, center, self.childList ]) {
            NSView *container = [column containerInPane:self];
            [container setFrameSize:NSMakeSize(300, NSHeight(columns.bounds))];
            [columns addArrangedSubview:container];
            [columns setHoldingPriority:260 forSubviewAtIndex:columns.arrangedSubviews.count - 1];
            NSLayoutConstraint *minimum = [container.widthAnchor constraintGreaterThanOrEqualToConstant:64];
            minimum.priority = NSLayoutPriorityDefaultHigh;
            minimum.active = YES;
        }
        columns.autosaveName = @"SpiralColumnWidths";
        pin(columns, self.body);
    } else {
        NSCollectionViewFlowLayout *flow = (NSCollectionViewFlowLayout *)self.icons.collectionViewLayout;
        CGFloat size = tileIconSize(self);
        flow.itemSize = NSMakeSize(MAX(100, size + 38), size + 47);
        flow.minimumLineSpacing = 8;
        flow.minimumInteritemSpacing = 6;
        flow.sectionInset = self.mode == 3 ? NSEdgeInsetsMake(6, 12, 6, 12) : NSEdgeInsetsMake(10, 12, 12, 12);
        flow.scrollDirection =
            self.mode == 3 ? NSCollectionViewScrollDirectionHorizontal : NSCollectionViewScrollDirectionVertical;
        self.iconsScroll.hasHorizontalScroller = self.mode == 3;
        self.iconsScroll.hasVerticalScroller = self.mode == 0;
        if (self.mode == 3) {
            if (!self.large) {
                self.large = [[SPPreview alloc] initWithFrame:NSMakeRect(0, 0, 400, 320)];
                self.large.translatesAutoresizingMaskIntoConstraints = NO;
                [self.body addSubview:self.large];
                [self.large.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor].active = YES;
                [self.large.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor].active = YES;
                [self.large.topAnchor constraintEqualToAnchor:self.body.topAnchor].active = YES;
                [self.large.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor constant:-124].active =
                    YES;
            }
            self.large.hidden = NO;
            self.iconsScroll.translatesAutoresizingMaskIntoConstraints = NO;
            [self.body addSubview:self.iconsScroll];
            [self.iconsScroll.heightAnchor constraintEqualToConstant:124].active = YES;
            [self.iconsScroll.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor].active = YES;
            [self.iconsScroll.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor].active = YES;
            [self.iconsScroll.bottomAnchor constraintEqualToAnchor:self.body.bottomAnchor].active = YES;
        } else {
            pin(self.iconsScroll, self.body);
        }
    }
    [self.body addSubview:self.message];
    self.message.translatesAutoresizingMaskIntoConstraints = NO;
    [self.message.centerYAnchor constraintEqualToAnchor:self.body.centerYAnchor].active = YES;
    [self.message.leadingAnchor constraintEqualToAnchor:self.body.leadingAnchor constant:22].active = YES;
    [self.message.trailingAnchor constraintEqualToAnchor:self.body.trailingAnchor constant:-22].active = YES;
    [self display:selected];
    if (self.mode == 2 && self.listing) [self loadColumn:YES];
}
- (void)viewDidLayout {
    [super viewDidLayout];
    [self adaptColumns];
}
- (void)adaptColumns {
    if (!self.list || self.mode != 1) return;
    CGFloat width = self.body.bounds.size.width;
    if (width <= 0) return;
    BOOL adaptive = [prefs() boolForKey:@"AdaptiveColumns"];
    BOOL changed = self.fittedWidth != width;
    self.fittedWidth = width;
    for (NSTableColumn *column in self.list.tableColumns) {
        NSString *key = column.identifier;
        if ([key isEqual:@"name"]) continue;
        BOOL show = [self.visibleColumns containsObject:key];
        if (adaptive && ![self.pinnedColumns containsObject:key]) {
            if ([key isEqual:@"kind"] && width < 698) show = NO;
            if ([key isEqual:@"modified"] && width < 515) show = NO;
            if ([key isEqual:@"size"] && width < 306) show = NO;
        }
        if (column.hidden == show) {
            column.hidden = !show;
            changed = YES;
        }
    }
    if (changed && adaptive && self.rowsScroll.contentSize.width > 0) {
        // Collapse the old document width as well as the columns when creating a second pane.
        NSTableColumn *name = [self.list tableColumnWithIdentifier:@"name"];
        CGFloat difference = self.rowsScroll.contentSize.width - self.list.frame.size.width;
        name.width = MAX(name.minWidth, name.width + difference);
        [self.list sizeToFit];
    }
}
- (void)adjustItemSize {
    if (self.mode == 0) {
        NSCollectionViewFlowLayout *flow = (NSCollectionViewFlowLayout *)self.icons.collectionViewLayout;
        NSSize size = NSMakeSize(MAX(100, self.iconSize + 38), self.iconSize + 47);
        if (NSEqualSizes(flow.itemSize, size)) return;
        flow.itemSize = size;
        [flow invalidateLayout];
        [(SPGrid *)self.icons updatePreviews];
    } else if (self.mode != 3) {
        CGFloat height = [@[ @22, @27, @35 ][self.density] doubleValue];
        if (self.list.rowHeight == height && (!self.center || self.center.rowHeight == height)) return;
        self.list.rowHeight = self.parentList.rowHeight = self.center.rowHeight = self.childList.rowHeight =
            height;
    }
}
- (void)zoom:(NSInteger)steps {
    if (self.mode == 3) return;
    if (self.mode == 0)
        self.iconSize = std::clamp<CGFloat>(self.iconSize + 12 * steps, 40, 160);
    else
        self.density = std::clamp<NSInteger>(self.density + steps, 0, 2);
    [self adjustItemSize];
    if (self.chosen.count) [self selectPaths:pathsOf(self.chosen)];
}
- (void)fitZoom {
    self.iconSize = std::clamp<CGFloat>([prefs() doubleForKey:@"IconSize"], 40, 160);
    self.density = std::clamp<NSInteger>([prefs() integerForKey:@"Density"], 0, 2);
    [self zoom:0];
}
- (SPTable *)currentTable {
    return self.mode == 2 ? self.center : (SPTable *)self.list;
}
- (BOOL)gridMode {
    return self.mode == 0 || self.mode == 3;
}
- (void)focus {
    [self activate];
    [self.view.window makeFirstResponder:self.gridMode ? (NSView *)self.icons : [self currentTable]];
}
- (void)activate {
    [self.host activate:self];
}
- (BOOL)networkLocation {
    NSString *path = self.url.path;
    NSDictionary *volume = volumeContaining(spiralApp().volumes, path);
    return volume ? [volume[@"remote"] boolValue] : [path hasPrefix:@"/Volumes/"];
}
- (void)updatePath {
    if (!self.path.hidden) [self.path displayFolder:self.url];
}
- (void)crumb:(SPPathBar *)path {
    NSURL *url = [path locationForItem:path.clickedPathItem];
    if (url) {
        if (self.query.length || ![self.url.path isEqual:url.path]) [self go:url];
        [self focus];
    }
}
- (void)go:(NSURL *)url {
    [self visit:url query:@"" recursive:self.recursive select:nil];
}
- (NSDictionary *)state {
    NSMutableDictionary *state = [@{
        @"path" : self.url.path ?: NSHomeDirectory(),
        @"query" : self.query,
        @"recursive" : @(self.recursive),
        @"view" : @(self.mode),
        @"hidden" : @(self.hidden),
        @"sort" : self.sortKey,
        @"ascending" : @(self.ascending),
        @"density" : @(self.density),
        @"zoom" : @(self.iconSize)
    } mutableCopy];
    NSDictionary *viewport = self.pendingViewport ?: [self viewport];
    if (viewport.count) state[@"viewport"] = viewport;
    if (self.mountedShare) state[@"share"] = self.mountedShare;
    if (self.visibleColumns.count) {
        state[@"columns"] = self.visibleColumns.allObjects;
        state[@"pinnedColumns"] = self.pinnedColumns.allObjects;
    }
    if (self.pendingSelection.count && self.pendingSelection.count <= 256)
        state[@"selected"] = self.pendingSelection;
    else if (self.chosen.count && self.chosen.count <= 256)
        state[@"selected"] = pathsOf(self.chosen);
    return state;
}
- (void)restore:(NSDictionary *)state {
    self.restoring = YES;
    NSURL *folder = directoryURL(state[@"path"]).standardizedURL;
    self.mountedShare = currentShareStamp(folder.path);
    if (!sameShare(state[@"share"], self.mountedShare)) {
        self.host.linked = nil;
        self.mountedShare = currentShareStamp(homeURL().path);
        [self go:homeURL()];
        self.restoring = NO;
        self.restoreNotice = @"Share changed or unavailable. Reopen it from Locations.";
        [self sync];
        return;
    }
    [self applyView:state];
    [self visit:folder query:state[@"query"] recursive:[state[@"recursive"] boolValue] select:state[@"selected"]];
    self.pendingViewport = state[@"viewport"];
    self.restoring = NO;
}
- (void)applyView:(NSDictionary *)state {
    self.mode = std::clamp<NSInteger>([state[@"view"] integerValue], 0, 3);
    if ([state[@"columns"] isKindOfClass:NSArray.class]) {
        self.visibleColumns = [NSMutableSet setWithArray:state[@"columns"]];
        [self.visibleColumns addObject:@"name"];
        self.pinnedColumns = [NSMutableSet setWithArray:state[@"pinnedColumns"] ?: @[]];
        self.fittedWidth = 0;
        [self adaptColumns];
    }
    self.hidden = [state[@"hidden"] boolValue];
    self.sortKey = [sortKeys() containsObject:state[@"sort"]] ? state[@"sort"] : @"name";
    self.ascending = [state[@"ascending"] boolValue];
    if (state[@"density"]) self.density = std::clamp<NSInteger>([state[@"density"] integerValue], 0, 2);
    if (state[@"zoom"]) self.iconSize = std::clamp<CGFloat>([state[@"zoom"] doubleValue], 40, 160);
}
- (void)revealItem:(SPNode *)node {
    if (!node) return;
    [self visit:node.url.URLByDeletingLastPathComponent
             query:@""
         recursive:self.recursive
            select:@[ node.url.path ]
        showHidden:node.hidden];
}
- (void)visit:(NSURL *)url query:(NSString *)query recursive:(BOOL)recursive select:(NSArray *)paths {
    [self visit:url query:query recursive:recursive select:paths showHidden:NO];
}
- (void)visit:(NSURL *)url
         query:(NSString *)query
     recursive:(BOOL)recursive
        select:(NSArray *)paths
    showHidden:(BOOL)showHidden {
    if (!url.isFileURL) return;
    [self cancelRename];
    if (!self.restoring && self.url && (![url.path isEqual:self.url.path] || ![self.query isEqual:query])) {
        [self.past addObject:self.state];
        if (self.past.count > 128) [self.past removeObjectAtIndex:0];
        [self.future removeAllObjects];
    }
    BOOL focus = self.isViewLoaded && (self.view.window.firstResponder == self.currentTable ||
                                       self.view.window.firstResponder == self.icons);
    NSString *previous = self.url.path;
    self.url = directoryURL(url.standardizedURL.path);
    if (!self.restoring) self.mountedShare = currentShareStamp(self.url.path);
    self.restoreNotice = nil;
    NSDictionary *preset = [prefs() dictionaryForKey:@"FolderViews"][self.url.path];
    if (!self.restoring && preset && [sortKeys() containsObject:preset[@"sort"]]) [self applyView:preset];
    if (showHidden) self.hidden = YES;
    self.query = query ?: @"";
    self.recursive = recursive;
    self.chosen = @[];
    self.listing = nil;
    self.pendingSelection = paths ?: @[];
    self.pendingViewport = nil;
    [self watchFolder];
    // Start I/O before AppKit updates the path bar, selection and toolbar.
    [self refilter];
    if (!self.body || self.displayedMode != self.mode || !self.message.superview)
        [self style];
    else {
        [self.parentList reset];
        [self display:@[]];
    }
    [self adjustItemSize];
    if (focus && self.host.active == self) [self focus];
    if (previous && ![previous isEqual:self.url.path]) [self.host.linked follow:self];
}
- (void)step:(BOOL)back {
    [self jumpBy:back ? -1 : 1];
}
- (void)jumpBy:(NSInteger)offset {
    if (!offset || offset < -(NSInteger)self.past.count || offset > (NSInteger)self.future.count) return;
    NSMutableArray *from = offset < 0 ? self.past : self.future;
    NSMutableArray *to = offset < 0 ? self.future : self.past;
    NSDictionary *target = self.state;
    for (NSInteger steps = std::abs(offset); steps; --steps) {
        [to addObject:target];
        target = from.lastObject;
        [from removeLastObject];
    }
    [self restore:target];
}
- (NSMenu *)historyMenu {
    NSMutableArray *entries = self.past.mutableCopy;
    [entries addObject:self.state];
    [entries addObjectsFromArray:self.future.reverseObjectEnumerator.allObjects];
    NSMenu *menu = [NSMenu new];
    NSInteger offset = -(NSInteger)self.past.count;
    for (NSDictionary *entry in entries) {
        NSString *path = [entry[@"path"] stringByAbbreviatingWithTildeInPath];
        NSString *query = entry[@"query"];
        NSString *title = query.length ? [NSString stringWithFormat:@"%@  ·  %@", path, query] : path;
        NSMenuItem *item = command(menu, title, @selector(selectHistory:), @"", self);
        item.image = symbol(query.length ? @"magnifyingglass" : @"folder");
        item.tag = offset++;
        item.state = item.tag == 0;
        item.toolTip = entry[@"path"];
    }
    return menu;
}
- (void)selectHistory:(NSMenuItem *)item {
    [self jumpBy:item.tag];
    [self focus];
}
- (void)watchFolder {
    [self.reader stop];
    self.reader = [[SPFolderReader alloc] initWithFolder:self.url];
    __weak SPPane *weak = self;
    self.watch = [[SPFolderWatch alloc] initWithFolder:self.url
                                               changed:^{
                                                   SPPane *pane = weak;
                                                   [pane.reader invalidate];
                                                   if (pane.loading)
                                                       pane.dirty = YES;
                                                   else
                                                       [pane schedule];
                                               }];
}
- (void)schedule {
    [self.delay invalidate];
    __weak SPPane *weak = self;
    self.delay = [NSTimer scheduledTimerWithTimeInterval:.18
                                                 repeats:NO
                                                   block:^(NSTimer *) {
                                                       [weak reload];
                                                   }];
}
- (void)toggleScope:(id)sender {
    self.recursive = !self.recursive;
    [self refilter];
}
- (void)clear:(id)sender {
    [self filter:@""];
    [self focus];
}
- (void)filter:(NSString *)text {
    ++self.loadNumber;
    self.query = text ?: @"";
    [self.delay invalidate];
    if (self.reader.hasSnapshot && !self.indexed && !(self.query.length && self.recursive)) {
        [self refilter];
    } else {
        [self.reader cancelSearch];
        self.loading = YES;
        __weak SPPane *weak = self;
        self.delay = [NSTimer scheduledTimerWithTimeInterval:.14
                                                     repeats:NO
                                                       block:^(NSTimer *) {
                                                           [weak refilter];
                                                       }];
    }
    [self.host sync];
}
- (BOOL)indexed {
    return usesSpotlight(self.query);
}
- (void)stop {
    ++self.loadNumber;
    [self cancelRename];
    [self.reader stop];
    self.reader = nil;
    [self.parentList reset];
    [self.childList reset];
    [self.delay invalidate];
    self.watch = nil;
}
- (void)dealloc {
    [self stop];
}
- (SPReadOptions)readOptions {
    return {[self descriptor:self.sortKey ascending:self.ascending], self.hidden,
            [prefs() boolForKey:@"FoldersFirst"]};
}
- (BOOL)displaysChangesIn:(NSSet<NSString *> *)folders {
    if (!folders.count || !self.url) return NO;
    NSString *path = self.url.path;
    if ([folders containsObject:path] || [self.query hasPrefix:@"mac:"]) return YES;
    if (self.mode == 2 && ([folders containsObject:self.parentList.folder.path] ||
                           [folders containsObject:self.childList.folder.path]))
        return YES;
    if (self.mode == 1 && [(SPTable *)self.list showsFolders:folders]) return YES;
    if (self.query.length && (self.recursive || self.indexed)) {
        NSString *prefix = [path isEqual:@"/"] ? path : [path stringByAppendingString:@"/"];
        for (NSString *folder in folders)
            if ([folder hasPrefix:prefix]) return YES;
    }
    return NO;
}
- (void)reload {
    [self.reader invalidate];
    [self refilter];
}
- (void)refilter {
    if (!self.reader) return;
    if (self.editingItem) {
        self.dirty = YES;
        return;
    }
    [self.delay invalidate];
    self.loading = YES;
    self.dirty = NO;
    self.message.hidden = YES;
    __weak SPPane *weak = self;
    NSUInteger load = ++self.loadNumber;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        SPPane *pane = weak;
        if (pane.loading && load == pane.loadNumber) [pane.spinner startAnimation:nil];
    });
    SPListingHandler preview = nil;
    if (!self.listing) {
        preview = ^(SPListing *early) {
            // A queued final result wins without holding up the first page of a large folder.
            dispatch_async(dispatch_get_main_queue(), ^{
                SPPane *pane = weak;
                if (load != pane.loadNumber || !pane.loading || pane.listing) return;
                pane.listing = early;
                if (early.limited) {
                    [pane display:@[]];
                } else {
                    pane.keepViewport = pane.pendingViewport != nil;
                    [pane display:pane.pendingSelection];
                    pane.keepViewport = NO;
                    if (pane.pendingViewport) [pane restoreViewport:pane.pendingViewport];
                    pane.pendingViewport = nil;
                    pane.pendingSelection = nil;
                }
            });
        };
    }
    SPReadOptions options = self.readOptions;
    options.previewRecent = preview && !self.networkLocation && !self.query.length;
    [self.reader search:self.query
              recursive:self.recursive
                options:options
              firstPage:preview
             completion:^(SPListing *listing) {
                 [weak finish:listing];
             }];
}
- (NSRect)frameAt:(NSInteger)row {
    if (!self.gridMode) return [self.currentTable rectOfRow:row];
    NSIndexPath *index = [NSIndexPath indexPathForItem:row inSection:0];
    return [self.icons layoutAttributesForItemAtIndexPath:index].frame;
}
- (NSDictionary *)viewport {
    if (!self.listing.items.count || self.mode != self.displayedMode) return nil;
    NSView *view = self.gridMode ? (NSView *)self.icons : self.currentTable;
    NSRect visible = view.visibleRect;
    CGFloat origin = self.mode == 3 ? NSMinX(visible) : NSMinY(visible);
    if (origin <= 0) return @{};
    NSInteger row = NSNotFound;
    if (self.gridMode) {
        for (NSIndexPath *path in self.icons.indexPathsForVisibleItems) row = MIN(row, path.item);
    } else
        row = [self.currentTable rowsInRect:visible].location;
    SPNode *item = [self itemAtRow:row];
    if (!item) return nil;
    NSRect frame = [self frameAt:row];
    return @{
        @"path" : item.url.path,
        @"row" : @(row),
        @"offset" : @(origin - (self.mode == 3 ? NSMinX(frame) : NSMinY(frame)))
    };
}
- (void)restoreViewport:(NSDictionary *)saved {
    if (!saved.count || !self.listing.items.count) return;
    NSInteger row = [saved[@"row"] integerValue];
    NSString *path = saved[@"path"];
    if (![[self itemAtRow:row].url.path isEqual:path]) {
        NSString *name = path.lastPathComponent;
        NSArray *items = self.visibleItems;
        NSUInteger found = [items indexOfObjectPassingTest:^BOOL(SPNode *node, NSUInteger, BOOL *) {
            return [node.name isEqual:name] && [node.url.path isEqual:path];
        }];
        row = found == NSNotFound ? MIN(MAX(row, 0), (NSInteger)items.count - 1) : (NSInteger)found;
    }
    if (row < 0) return;
    NSView *view = self.gridMode ? (NSView *)self.icons : self.currentTable;
    [view layoutSubtreeIfNeeded];
    NSRect target = [self frameAt:row];
    NSPoint point = view.visibleRect.origin;
    CGFloat offset = [saved[@"offset"] doubleValue];
    if (self.mode == 3)
        point.x = NSMinX(target) + offset;
    else
        point.y = NSMinY(target) + offset;
    [view scrollPoint:point];
}
- (void)finish:(SPListing *)listing {
    BOOL unchanged = self.listing.items.count && self.listing.items == listing.items && !self.pendingSelection &&
                     !self.query.length && !self.listing.limited && !self.editingItem && !listing.problem;
    NSDictionary *saved = self.pendingViewport;
    if (!saved && self.listing && !self.pendingSelection && !self.listing.limited) saved = self.viewport;
    self.loading = NO;
    self.listing = listing;
    [self.spinner stopAnimation:nil];
    if (unchanged) {
        [self sync];
    } else {
        self.keepViewport = saved != nil;
        [self display:self.pendingSelection ?: pathsOf(self.chosen)];
        self.keepViewport = NO;
        if (saved) [self restoreViewport:saved];
    }
    self.pendingViewport = nil;
    self.pendingSelection = nil;
    if (self.mode == 2) [self loadColumn:YES];
    if (self.dirty) [self schedule];
}
- (void)loadColumn:(BOOL)parent {
    if (!self.url || self.mode != 2) return;
    if (parent) {
        NSURL *folder = self.url.URLByDeletingLastPathComponent;
        [self.parentList showDirectory:[folder.path isEqual:self.url.path] ? nil : folder
                                inPane:self
                              selected:self.url.path];
    } else {
        SPNode *item = self.chosen.count == 1 ? self.chosen.firstObject : nil;
        [self.childList showDirectory:item.folder && !item.unavailable ? item.url : nil inPane:self selected:nil];
    }
}
- (void)columnClicked:(SPTable *)table {
    NSInteger row = table.selectedRow;
    if (row < 0 || row >= table.numberOfRows) return;
    SPNode *node = [table itemAtRow:row];
    [self activate];
    [self visit:node.folder ? node.url : node.url.URLByDeletingLastPathComponent
            query:@""
        recursive:self.recursive
           select:node.folder ? nil : @[ node.url.path ]];
    [self focus];
}

- (void)display:(NSArray *)selected {
    self.updating = YES;
    NSSortDescriptor *sort = self.list.sortDescriptors.firstObject;
    if (![sort.key isEqual:self.sortKey] || sort.ascending != self.ascending)
        self.list.sortDescriptors = @[ [self descriptor:self.sortKey ascending:self.ascending] ];
    if (self.gridMode) {
        [(SPGrid *)self.icons clearPrefetch];
        [self.icons reloadData];
    } else
        [self.currentTable showItems:self.listing.items];
    self.message.hidden = !self.listing || self.listing.items.count > 0;
    if (!self.message.hidden)
        self.message.stringValue = self.listing.problem
                                       ?: (self.listing.skipped ? @"Couldn’t read these items"
                                           : self.query.length  ? @"No matching items"
                                                                : @"This folder is empty");
    if (self.mode == 3 && !selected.count && self.listing.items.count)
        selected = @[ self.listing.items.firstObject.url.path ];
    [self selectPaths:selected];
}
- (void)selectPaths:(NSArray *)paths {
    self.updating = YES;
    NSMutableIndexSet *indexes = [NSMutableIndexSet new];
    if (paths.count == 1) {
        NSString *path = paths.firstObject, *name = path.lastPathComponent;
        [self.visibleItems enumerateObjectsUsingBlock:^(SPNode *node, NSUInteger i, BOOL *stop) {
            // Avoid materializing a URL path for every row on Back or Reveal.
            if ([node.name isEqual:name] && [node.url.path isEqual:path]) {
                [indexes addIndex:i];
                *stop = YES;
            }
        }];
    } else if (paths.count) {
        NSSet *matches = [NSSet setWithArray:paths];
        [self.visibleItems enumerateObjectsUsingBlock:^(SPNode *node, NSUInteger i, BOOL *stop) {
            if (![matches containsObject:node.url.path]) return;
            [indexes addIndex:i];
            *stop = indexes.count == matches.count;
        }];
    }
    if (self.gridMode) {
        NSMutableSet *selection = [NSMutableSet new];
        [indexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *) {
            [selection addObject:[NSIndexPath indexPathForItem:i inSection:0]];
        }];
        if (![self.icons.selectionIndexPaths isEqual:selection]) self.icons.selectionIndexPaths = selection;
        if (indexes.count && !self.keepViewport)
            [self.icons
                scrollToItemsAtIndexPaths:[NSSet setWithObject:[NSIndexPath indexPathForItem:indexes.firstIndex
                                                                                   inSection:0]]
                           scrollPosition:self.mode == 3 ? NSCollectionViewScrollPositionNearestHorizontalEdge
                                                         : NSCollectionViewScrollPositionNearestVerticalEdge];
    } else {
        if (![self.currentTable.selectedRowIndexes isEqual:indexes])
            [self.currentTable selectRowIndexes:indexes byExtendingSelection:NO];
        if (indexes.count && !self.keepViewport) [self.currentTable scrollRowToVisible:indexes.firstIndex];
    }
    self.updating = NO;
    [self sync];
}
- (void)sync {
    if (self.updating) return;
    NSIndexSet *selection = self.gridMode ? self.icons.selectionIndexes : self.currentTable.selectedRowIndexes;
    NSMutableArray *chosen = [NSMutableArray arrayWithCapacity:selection.count];
    [selection enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *) {
        SPNode *item = [self itemAtRow:row];
        if (item) [chosen addObject:item];
    }];
    // A selection made on the first page takes precedence over restoring a history entry.
    if (self.loading && self.listing.limited && chosen.count) self.pendingSelection = nil;
    self.chosen = chosen;
    if (self.mode == 2) [self loadColumn:NO];
    if (self.mode == 3) {
        [self.large display:self.chosen pane:self];
    }
    [self updatePath];
    NSUInteger visible = self.mode == 1 ? self.list.numberOfRows : self.listing.items.count;
    NSString *count = number(visible);
    if (self.listing.limited) count = [count stringByAppendingString:@"+"];
    NSString *status = [NSString stringWithFormat:@"%@ %@", count, visible == 1 ? @"item" : @"items"];
    if (self.chosen.count) {
        uint64_t total = 0;
        for (SPNode *n in self.chosen)
            if (!n.folder && !n.package) total += n.size.unsignedLongLongValue;
        status = [NSString stringWithFormat:@"%@ of %@ selected", number(self.chosen.count), count];
        if (total) status = [status stringByAppendingFormat:@" · %@", sizeText(total)];
    } else if (self.listing.available && !self.host.right)
        status =
            [status stringByAppendingFormat:@" · %@ free", sizeText(self.listing.available.unsignedLongLongValue)];
    if (self.listing.skipped)
        status = [status stringByAppendingFormat:@" · %@ unread", number(self.listing.skipped)];
    if (self.listing.problem && self.listing.items.count)
        status = [status stringByAppendingString:@" · Incomplete listing"];
    if (self.chosen.count || self.query.length) self.restoreNotice = nil;
    self.summary.stringValue = self.restoreNotice ?: status;
    self.summary.toolTip =
        self.listing.problem
            ?: (self.restoreNotice
                    ?: (self.listing.limited ? @"Results are limited. Narrow the search to see more." : status));
    [self.host sync];
}
- (NSTextField *)selectedLabel {
    if (self.gridMode) {
        NSIndexPath *path = self.icons.selectionIndexPaths.anyObject;
        return path ? [self.icons itemAtIndexPath:path].textField : nil;
    }
    SPTable *table = self.currentTable;
    NSInteger row = table.selectedRow;
    NSInteger column = [table columnWithIdentifier:@"name"];
    if (row < 0 || column < 0) return nil;
    [table scrollRowToVisible:row];
    SPFileCell *cell = [table viewAtColumn:column row:row makeIfNecessary:YES];
    return cell.textField;
}
- (void)endRename {
    self.editingItem = nil;
    self.nameField = nil;
    if (self.dirty) [self schedule];
}
- (SPNode *)itemAtRow:(NSInteger)row {
    if (row < 0) return nil;
    if (self.mode == 1) return row < self.list.numberOfRows ? [self.list itemAtRow:row] : nil;
    return (NSUInteger)row < self.listing.items.count ? self.listing.items[row] : nil;
}
- (NSArray<SPNode *> *)visibleItems {
    if (self.mode != 1 || (NSUInteger)self.list.numberOfRows == self.listing.items.count)
        return self.listing.items;
    NSMutableArray *visible = [NSMutableArray arrayWithCapacity:self.list.numberOfRows];
    for (NSInteger row = 0; row < self.list.numberOfRows; ++row) [visible addObject:[self.list itemAtRow:row]];
    return visible;
}
- (NSProgress *)readChildren:(NSURL *)url completion:(SPListingHandler)completion {
    return [self.reader contentsOf:url options:self.readOptions completion:completion];
}
- (void)sortUsing:(NSSortDescriptor *)sort {
    if (!sort || self.updating) return;
    self.sortKey = sort.key;
    self.ascending = sort.ascending;
    [self refilter];
}
- (void)openRow:(NSTableView *)table {
    if (table.clickedRow >= 0) [self.host run:@"open"];
}
- (NSInteger)collectionView:(NSCollectionView *)collection numberOfItemsInSection:(NSInteger)section {
    return self.listing.items.count;
}
- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collection
     itemForRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    SPTile *tile = (SPTile *)[collection makeItemWithIdentifier:@"file" forIndexPath:path];
    [tile display:self.listing.items[path.item] size:tileIconSize(self)];
    [(SPGrid *)collection finishPrefetch:path];
    return tile;
}
- (void)collectionView:(NSCollectionView *)collection
                    willDisplayItem:(NSCollectionViewItem *)item
    forRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    SPTile *tile = (SPTile *)item;
    if (!tile.artwork && (NSUInteger)path.item < self.listing.items.count)
        [tile display:self.listing.items[path.item] size:tileIconSize(self)];
}
- (void)collectionView:(NSCollectionView *)collection
               didEndDisplayingItem:(NSCollectionViewItem *)item
    forRepresentedObjectAtIndexPath:(NSIndexPath *)path {
    [(SPTile *)item stopObserving];
}
- (void)collectionView:(NSCollectionView *)collection didSelectItemsAtIndexPaths:(NSSet *)paths {
    if (self.gridMode) [self sync];
}
- (void)collectionView:(NSCollectionView *)collection didDeselectItemsAtIndexPaths:(NSSet *)paths {
    if (self.gridMode) [self sync];
}
- (id<NSPasteboardWriting>)collectionView:(NSCollectionView *)collection
       pasteboardWriterForItemAtIndexPath:(NSIndexPath *)path {
    return fileWriter([self itemAtRow:path.item]);
}
- (NSURL *)destinationAtIndexPath:(NSIndexPath *)path operation:(NSCollectionViewDropOperation)operation {
    SPNode *item = path && operation == NSCollectionViewDropOn ? [self itemAtRow:path.item] : nil;
    return item.folder ? item.url : self.url;
}
- (NSDragOperation)collectionView:(NSCollectionView *)collection
                     validateDrop:(id<NSDraggingInfo>)info
                proposedIndexPath:(NSIndexPath **)index
                    dropOperation:(NSCollectionViewDropOperation *)operation {
    if (!*index || ![self itemAtRow:(*index).item].folder) *operation = NSCollectionViewDropBefore;
    return validateFileDrop(info, [self destinationAtIndexPath:*index operation:*operation]);
}
- (BOOL)collectionView:(NSCollectionView *)collection
            acceptDrop:(id<NSDraggingInfo>)info
             indexPath:(NSIndexPath *)path
         dropOperation:(NSCollectionViewDropOperation)operation {
    return acceptFileDrop(info, [self destinationAtIndexPath:path operation:operation], self);
}
@end
