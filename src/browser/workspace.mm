#import "browser/artwork.hpp"
#import "app/shortcuts.hpp"
#import "browser/forms.hpp"
#import "browser/inspection.hpp"
#import "browser/linked.hpp"

@implementation SPWorkspace {
    SPFileIcon *_proxy;
}
- (instancetype)initWithURL:(NSURL *)url state:(NSDictionary *)state {
    NSWindow *w = [[SPBrowserWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 1120, 704)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                            NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    if (!(self = [super initWithWindow:w])) return nil;
    self.tabName = state[@"name"];
    self.pinned = [state[@"pinned"] boolValue];
    w.delegate = self;
    w.releasedWhenClosed = NO;
    w.tabbingIdentifier = @"SpiralWorkspace";
    w.tabbingMode = NSWindowTabbingModeDisallowed;
    w.toolbarStyle = NSWindowToolbarStyleUnified;
    w.titlebarAppearsTransparent = YES;
    w.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    w.minSize = NSMakeSize(660, 390);
    self.split = [NSSplitViewController new];
    self.split.splitView.vertical = YES;
    self.panes = [NSSplitViewController new];
    self.panes.splitView.vertical =
        state[@"sideBySide"] ? [state[@"sideBySide"] boolValue] : ![prefs() boolForKey:@"VerticalSplit"];
    self.closedPane = state[@"closedPane"];
    self.closedFirst = [state[@"closedFirst"] boolValue];
    self.lastFraction = [state[@"fraction"] doubleValue] ?: .5;
    self.left = self.active = [[SPPane alloc] initWithHost:self];
    [self.panes addSplitViewItem:[NSSplitViewItem splitViewItemWithViewController:self.left]];
    [self makeSidebar];
    [self.split addSplitViewItem:self.side];
    NSSplitViewItem *center = [NSSplitViewItem splitViewItemWithViewController:self.panes];
    center.minimumThickness = 315;
    [self.split addSplitViewItem:center];
    [self makeInfo];
    [self.split addSplitViewItem:self.info];
    self.info.collapsed = state ? ![state[@"info"] boolValue] : ![prefs() boolForKey:@"Inspector"];
    self.side.collapsed = state ? [state[@"noSidebar"] boolValue] : ![prefs() boolForKey:@"Sidebar"];
    w.contentViewController = self.split;
    self.search = [NSSearchField new];
    self.search.placeholderString = @"Search";
    self.search.delegate = self;
    self.search.toolTip = @"Search by name, ext:pdf, tag:Work, kind:folder, modified:7, >10M or -draft. Quote "
                          @"phrases. Try content:budget here or mac:budget across this Mac.";
    [self.search setAccessibilityLabel:@"Search current folder"];
    self.views = [NSSegmentedControl segmentedControlWithImages:@[
        symbol(@"square.grid.2x2"), symbol(@"list.bullet"), symbol(@"rectangle.split.3x1"),
        symbol(@"rectangle.on.rectangle")
    ]
                                                   trackingMode:NSSegmentSwitchTrackingSelectOne
                                                         target:self
                                                         action:@selector(changeView:)];
    for (NSInteger i = 0; i < 4; i++)
        [self.views setToolTip:commandHint([NSString stringWithFormat:@"view%ld", (long)i], viewNames()[i])
                    forSegment:i];
    [self.views setAccessibilityLabel:@"View as"];
    NSToolbar *bar = [[NSToolbar alloc] initWithIdentifier:@"SpiralBrowser2"];
    bar.delegate = self;
    bar.displayMode = NSToolbarDisplayModeIconOnly;
    bar.allowsUserCustomization = YES;
    bar.autosavesConfiguration = YES;
    w.toolbar = bar;
    [w setContentSize:NSMakeSize(1120, 704)];
    [w center];
    if (!spiralApp().windows.count) [w setFrameAutosaveName:@"SpiralWorkspace"];
    if (!self.side.collapsed) {
        CGFloat width = [state[@"sidebarWidth"] doubleValue] ?: 206;
        [self.split.splitView setPosition:width ofDividerAtIndex:0];
    }
    [self reloadPlaces];
    if (state[@"left"])
        [self.left restore:state[@"left"]];
    else
        [self.left go:url];
    if (state[@"right"]) {
        [self addPane:state[@"right"] fraction:[state[@"fraction"] doubleValue] ?: .5];
        if ([state[@"second"] boolValue]) self.active = self.right;
        if (state[@"linked"] && [self.left.url.path isEqual:state[@"left"][@"path"]] &&
            [self.right.url.path isEqual:state[@"right"][@"path"]]) {
            SPPaneLink *link = [[SPPaneLink alloc] initWithRoots:state[@"linked"]];
            if (link && sameShare(state[@"left"][@"share"], currentShareStamp(link.roots.firstObject)) &&
                sameShare(state[@"right"][@"share"], currentShareStamp(link.roots.lastObject)))
                self.linked = link;
        }
    }
    [self sync];
    NSNotificationCenter *events = desktop().notificationCenter;
    for (NSString *event in @[
             NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification,
             NSWorkspaceDidRenameVolumeNotification
         ])
        [events addObserver:self selector:@selector(volumesChanged:) name:event object:nil];
    return self;
}
- (void)makeInfo {
    NSViewController *controller = [NSViewController new];
    controller.view = [NSView new];
    self.preview = [[SPPreview alloc] initWithFrame:NSMakeRect(0, 0, 231, 215)];
    self.filename = label(@"", 14);
    self.filename.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    _proxy = [SPFileIcon new];
    [_proxy.widthAnchor constraintEqualToConstant:18].active = YES;
    [_proxy.heightAnchor constraintEqualToConstant:18].active = YES;
    NSStackView *name = stack(@[ _proxy, self.filename ], NO, 6);
    self.details = [NSTextField wrappingLabelWithString:@""];
    self.details.selectable = YES;
    self.details.font = [NSFont systemFontOfSize:12];
    self.details.textColor = NSColor.secondaryLabelColor;
    NSStackView *tools = self.inspectorActions = stack(@[]);
    tools.distribution = NSStackViewDistributionFillEqually;
    for (NSString *key in @[ @"tags", @"share", @"path", @"scan" ]) {
        SPCommand *spec = specFor(key);
        NSButton *button = iconButton(spec.icon, spec.title, self, @selector(invoke:));
        button.identifier = key;
        [tools addArrangedSubview:button];
    }
    NSStackView *box = stack(@[ self.preview, name, self.details, tools ], YES, 14, 15);
    box.edgeInsets = NSEdgeInsetsMake(14, 15, 18, 15);
    [self.preview.heightAnchor constraintGreaterThanOrEqualToConstant:96].active = YES;
    pin(box, controller.view, YES);
    self.info = [NSSplitViewItem splitViewItemWithViewController:controller];
    self.info.canCollapse = YES;
    self.info.minimumThickness = 216;
    self.info.maximumThickness = 465;
    self.info.preferredThicknessFraction = .245;
}
- (void)syncTransfer {
    SPApplication *app = spiralApp();
    BOOL problem = !app.transfers.current && app.transferIssue;
    if (!problem && !app.transfers.current && self.transfer.hidden && !self.window.subtitle.length) return;
    self.transfer.hidden = !app.transfers.current && !problem;
    self.meter.hidden = self.stopTransfer.hidden = self.pauseTransfer.hidden = problem;
    self.detailsTransfer.image = symbol(problem ? @"exclamationmark.triangle" : @"arrow.down.circle");
    self.detailsTransfer.toolTip = problem ? @"Review the transfer in Transfers" : commandHint(@"transfers");
    [self.detailsTransfer setAccessibilityLabel:self.detailsTransfer.toolTip];
    if (problem) {
        self.operation.stringValue = @"Check Transfers";
        self.operation.toolTip = app.transferIssue.problem;
        self.window.subtitle = self.side.collapsed ? self.operation.stringValue : @"";
        return;
    }
    self.meter.doubleValue = app.transfers.current.progress.fractionCompleted * 100;
    self.operation.stringValue = app.activity ?: @"";
    self.operation.toolTip =
        app.transfers.pending.count
            ? [NSString stringWithFormat:@"%@ · %@ queued", app.activity, number(app.transfers.pending.count)]
            : app.activity;
    self.pauseTransfer.image = symbol(app.transfers.current.progress.paused ? @"play.circle" : @"pause.circle");
    self.pauseTransfer.toolTip = app.transfers.current.progress.paused ? @"Resume transfer" : @"Pause transfer";
    [self.pauseTransfer setAccessibilityLabel:self.pauseTransfer.toolTip];
    self.window.subtitle = app.transfers.current && self.side.collapsed ? app.activity : @"";
}
- (void)invoke:(id)sender {
    [spiralApp() execute:[sender identifier]];
}
- (void)changeView:(id)sender {
    [self run:[NSString stringWithFormat:@"view%ld", (long)self.views.selectedSegment]];
}
- (void)controlTextDidChange:(NSNotification *)note {
    if (note.object == self.search && !self.syncing) [self.active filter:self.search.stringValue];
}
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[
        @"sidebar", NSToolbarSidebarTrackingSeparatorItemIdentifier, @"back", @"forward", @"up",
        NSToolbarFlexibleSpaceItemIdentifier, @"views", @"more", @"find"
    ];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar {
    return [[self toolbarDefaultItemIdentifiers:toolbar] arrayByAddingObjectsFromArray:@[
        NSToolbarSpaceItemIdentifier,
        @"hidden",
        @"split",
        @"copyAcross",
        @"moveAcross",
        @"linked",
        @"compare",
        @"compareTree",
        @"openOther",
        @"zip",
        @"tab",
        @"pinTab",
        @"history",
        @"folder",
        @"refresh",
        @"sort",
        @"inspector",
        @"tags",
        @"share",
        @"trash",
        @"scan",
        @"duplicates",
        @"checksum",
        @"quick",
        @"terminal",
        @"editor",
        @"manager",
        @"palette",
        @"favorite",
        @"path",
        @"shelf",
        @"paste",
        @"go",
        @"location",
        @"connect",
        @"eject",
        @"serverPath",
        @"transfers"
    ]];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)bar
        itemForItemIdentifier:(NSString *)key
    willBeInsertedIntoToolbar:(BOOL)flag {
    SPCommand *spec = specFor(key);
    if (!spec) return nil;
    NSToolbarItem *item;
    if ([key isEqual:@"find"]) {
        NSSearchToolbarItem *search = [[NSSearchToolbarItem alloc] initWithItemIdentifier:key];
        search.searchField = self.search;
        search.preferredWidthForSearchField = 214;
        item = search;
    } else if ([key isEqual:@"more"] || [key isEqual:@"sort"]) {
        NSMenuToolbarItem *menu = [[NSMenuToolbarItem alloc] initWithItemIdentifier:key];
        if ([key isEqual:@"more"]) {
            menu.menu = [NSMenu new];
            menu.menu.delegate = self;
            menu.menu.autoenablesItems = NO;
            command(menu.menu, @"Actions", nil, @"", nil);
        } else
            menu.menu = [spiralApp() menuWithKeys:@[
                @"sort-name", @"sort-modified", @"sort-size", @"sort-kind", @"sort-created", @"sort-added", @"-",
                @"reverse", @"first"
            ]];
        menu.showsIndicator = NO;
        item = menu;
    } else {
        item = [[NSToolbarItem alloc] initWithItemIdentifier:key];
        if ([key isEqual:@"views"])
            item.view = self.views;
        else {
            item.target = self;
            item.action = @selector(toolbarAction:);
        }
    }
    if (!item.view) item.image = symbol(spec.icon) ?: symbol(@"folder");
    item.label = item.paletteLabel = spec.title;
    item.toolTip = commandHint(key);
    return item;
}
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    NSMenu *actions = self.context;
    for (NSMenuItem *item in actions.itemArray) {
        [actions removeItem:item];
        [menu addItem:item];
    }
    NSMenu *window =
        [spiralApp() menuWithKeys:@[ @"sidebar", @"inspector", @"split", @"hidden", @"-", @"palette" ]];
    addSubmenu(menu, @"Window", @"macwindow", window);
}
- (void)toolbarAction:(NSToolbarItem *)sender {
    NSString *key = sender.itemIdentifier;
    if (commandIn(key, {@"back", @"forward"}) && (NSEvent.modifierFlags & NSEventModifierFlagOption))
        key = @"history";
    [spiralApp() execute:key];
}
- (BOOL)validateToolbarItem:(NSToolbarItem *)item {
    return enabledCommand(item.itemIdentifier, self);
}
- (void)toggleSplit {
    if (self.right) {
        self.linked = nil;
        SPPane *remove = self.other;
        self.closedPane = remove.state;
        self.closedFirst = remove == self.left;
        self.lastFraction = [self.state[@"fraction"] doubleValue] ?: .5;
        [remove stop];
        [self.panes removeSplitViewItem:[self.panes splitViewItemForViewController:remove]];
        self.left = self.active;
        self.right = nil;
    } else {
        [self addPane:self.closedPane ?: self.active.state fraction:self.lastFraction ?: .5];
        self.closedPane = nil;
        self.closedFirst = NO;
    }
    [self.active sync];
    [self.active focus];
}
- (void)addPane:(NSDictionary *)state fraction:(CGFloat)fraction {
    SPPane *next = [[SPPane alloc] initWithHost:self];
    NSSplitViewItem *item = [NSSplitViewItem splitViewItemWithViewController:next];
    if (self.closedPane && self.closedFirst) {
        self.right = self.left;
        self.left = next;
        [self.panes insertSplitViewItem:item atIndex:0];
    } else {
        self.right = next;
        [self.panes addSplitViewItem:item];
    }
    [next restore:state];
    NSSplitView *split = self.panes.splitView;
    CGFloat length = split.vertical ? NSWidth(split.bounds) : NSHeight(split.bounds);
    [split setPosition:length * std::clamp<CGFloat>(fraction, .15, .85) ofDividerAtIndex:0];
}
- (SPPane *)other {
    return self.active == self.left ? self.right : self.left;
}
- (void)activate:(SPPane *)pane {
    if (self.active != pane && (pane == self.left || pane == self.right)) {
        self.active = pane;
        [self sync];
    }
}
- (void)refresh {
    [self.left reload];
    [self.right reload];
}
- (NSDictionary *)state {
    NSMutableDictionary *state = [@{
        @"left" : self.left.state,
        @"info" : @(!self.info.collapsed),
        @"noSidebar" : @(self.side.collapsed),
        @"second" : @(self.active == self.right)
    } mutableCopy];
    state[@"sideBySide"] = @(self.panes.splitView.vertical);
    if (!self.right && self.closedPane) {
        state[@"closedPane"] = self.closedPane;
        state[@"closedFirst"] = @(self.closedFirst);
        state[@"fraction"] = @(self.lastFraction);
    }
    if (self.tabName.length) state[@"name"] = self.tabName;
    if (self.pinned) state[@"pinned"] = @YES;
    if (!self.side.collapsed)
        state[@"sidebarWidth"] = @(NSMaxX(self.split.splitView.arrangedSubviews.firstObject.frame));
    if (self.right) {
        state[@"right"] = self.right.state;
        if (self.linked) state[@"linked"] = self.linked.roots;
        NSSplitView *split = self.panes.splitView;
        CGFloat total = split.vertical ? NSWidth(split.bounds) : NSHeight(split.bounds);
        CGFloat first = split.vertical ? NSWidth(self.left.view.frame) : NSHeight(self.left.view.frame);
        if (total > 0) state[@"fraction"] = @(first / total);
    }
    return state;
}

- (void)sync {
    if (self.syncing || !self.active.url) return;
    self.syncing = YES;
    NSString *title = [self.active.query hasPrefix:@"recent:"] ? @"Recents" : titleFor(self.active.url);
    if (![self.window.title isEqual:title]) self.window.title = title;
    NSURL *represented = self.active.networkLocation ? nil : self.active.url;
    if (self.window.representedURL != represented && ![self.window.representedURL.path isEqual:represented.path])
        self.window.representedURL = represented;
    NSString *tabTitle = self.tabName.length ? self.tabName : title;
    if (![self.window.tab.title isEqual:tabTitle]) self.window.tab.title = tabTitle;
    if (![self.window.tab.toolTip isEqual:self.active.url.path]) self.window.tab.toolTip = self.active.url.path;
    if (self.pinned && !self.window.tab.accessoryView)
        self.window.tab.accessoryView = iconButton(@"pin.fill", @"Unpin tab", self, @selector(unpin:));
    else if (!self.pinned && self.window.tab.accessoryView)
        self.window.tab.accessoryView = nil;
    if (self.views.selectedSegment != self.active.mode) self.views.selectedSegment = self.active.mode;
    if (![self.search.stringValue isEqual:self.active.query]) self.search.stringValue = self.active.query;
    for (SPPane *pane in self.right ? @[ self.left, self.right ] : @[ self.left ]) {
        if (!pane.url) continue;
        pane.banner.hidden = !self.right && !pane.query.length;
        if (pane.banner.hidden) continue;
        pane.linkIndicator.hidden = !self.linked;
        [self.linked updateIndicator:pane];
        pane.clearFilter.hidden = !pane.query.length;
        pane.scope.hidden = !pane.query.length || pane.indexed;
        pane.scope.title = pane.recursive ? @"With Subfolders" : @"This Folder";
        pane.heading.stringValue = pane.query.length
                                       ? [NSString stringWithFormat:@"%@  ·  %@", titleFor(pane.url), pane.query]
                                       : titleFor(pane.url);
        pane.heading.toolTip = [pane.url.path stringByAppendingString:@"\nDouble-click to edit the path"];
        pane.heading.textColor = pane == self.active ? NSColor.controlAccentColor : NSColor.secondaryLabelColor;
        if (![pane.folderIcon.folderURL.path isEqual:pane.url.path]) {
            [pane.folderIcon showFolder:pane.url size:18];
            pane.folderIcon.toolTip =
                [pane.url.path stringByAppendingString:@"\nClick to focus this pane or drag to use the folder"];
        }
    }
    [self highlightPlace];
    for (NSToolbarItem *item in self.window.toolbar.items) {
        if ([item.itemIdentifier isEqual:@"hidden"]) {
            item.image = symbol(self.active.hidden ? @"eye.fill" : @"eye.slash");
            item.toolTip =
                commandHint(@"hidden", self.active.hidden ? @"Hide hidden files" : @"Show hidden files");
        }
        if ([item.itemIdentifier isEqual:@"split"])
            item.image = symbol(self.right ? @"rectangle.split.2x1.fill" : @"rectangle.split.2x1");
    }
    [self.window.toolbar validateVisibleItems];
    [self syncTransfer];
    if (spiralApp().current == self) [spiralApp() refreshShelf];
    if (!self.info.collapsed) {
        for (NSButton *button in self.inspectorActions.arrangedSubviews)
            button.enabled = enabledForFiles(button.identifier, self.active, self.active.chosen, self.active.url);
        SPNode *item = self.active.chosen.firstObject;
        BOOL single = self.active.chosen.count == 1;
        self.filename.stringValue = single                     ? item.name
                                    : self.active.chosen.count ? self.active.summary.stringValue
                                                               : titleFor(self.active.url);
        self.filename.toolTip = single ? item.url.path : self.active.url.path;
        [self.preview display:self.active.chosen pane:self.active];
        _proxy.pane = self.active;
        _proxy.hidden = !single || !self.preview.icon.hidden;
        _proxy.files = _proxy.hidden ? nil : self.active.chosen;
        _proxy.image = _proxy.hidden ? nil : typeIcon(item, 18);
        _proxy.toolTip = _proxy.hidden ? nil : item.url.path;
        [_proxy setAccessibilityLabel:_proxy.hidden ? nil : item.name];
        if (!item) {
            [self.preview.icon showFolder:self.active.url size:160];
            self.preview.icon.hidden = NO;
        }
        self.details.stringValue =
            single
                ? [NSString
                      stringWithFormat:@"%@%@\n\nModified  %@\nCreated  %@\n\n%@\n%@", item.kind,
                                       item.folder || item.package
                                           ? @""
                                           : [@"  ·  "
                                                 stringByAppendingString:sizeText(
                                                                             item.size.unsignedLongLongValue)],
                                       dateText(item.modified), dateText(item.created),
                                       [item.tags componentsJoinedByString:@"  ·  "] ?: @"",
                                       item.url.URLByDeletingLastPathComponent.path
                                           .stringByAbbreviatingWithTildeInPath]
                : [NSString stringWithFormat:@"%@\n\n%@", self.active.url.path, self.active.summary.stringValue];
    } else {
        _proxy.files = nil;
        [self.preview display:nil pane:nil];
    }
    if (self.window.isMainWindow && QLPreviewPanel.sharedPreviewPanelExists &&
        QLPreviewPanel.sharedPreviewPanel.dataSource == self)
        [QLPreviewPanel.sharedPreviewPanel reloadData];
    self.syncing = NO;
}
- (void)windowDidBecomeMain:(NSNotification *)note {
    SPApplication *app = spiralApp();
    app.current = self;
    [app useMenu:app.browserMenu];
    // Each tab already maintains its own chrome. Switching it only changes the
    // destination of app-wide commands and the Quick Look owner.
    [app refreshShelf];
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.isVisible)
        [QLPreviewPanel.sharedPreviewPanel updateController];
}
- (void)unpin:(id)sender {
    self.pinned = NO;
    [self sync];
}
- (BOOL)windowShouldClose:(NSWindow *)sender {
    if (!self.pinned) return YES;
    if (sender.attachedSheet) return NO;
    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"Close the pinned tab “%@”?", sender.tab.title];
    [alert addButtonWithTitle:@"Keep Open"];
    [alert addButtonWithTitle:@"Close Tab"];
    [alert beginSheetModalForWindow:sender
                  completionHandler:^(NSModalResponse response) {
                      if (response == NSAlertSecondButtonReturn) [sender close];
                  }];
    return NO;
}
- (void)windowWillClose:(NSNotification *)note {
    [self endLocationEditing];
    [self.trashCheck cancel];
    [self.left stop];
    [self.right stop];
    [spiralApp() close:self];
}
- (void)newWindowForTab:(id)sender {
    [spiralApp() execute:@"tab"];
}
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
    return YES;
}
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.delegate = self;
    panel.dataSource = self;
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.delegate = nil;
    panel.dataSource = nil;
    self.previewURLs = nil;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return self.previewURLs ? self.previewURLs.count : self.active.chosen.count;
}
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    if (self.previewURLs) return (NSUInteger)index < self.previewURLs.count ? self.previewURLs[index] : nil;
    return (NSUInteger)index < self.active.chosen.count ? self.active.chosen[index].url : nil;
}
- (void)previewSelection {
    [self previewItems:nil];
}
- (void)previewItems:(NSArray<SPNode *> *)items {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    NSArray *urls = [items valueForKey:@"url"];
    if (panel.visible && panel.dataSource == self && (!urls || [self.previewURLs isEqual:urls])) {
        [panel orderOut:nil];
        self.previewURLs = nil;
        return;
    }
    if (!(items ?: self.active.chosen).count) return;
    self.previewURLs = urls;
    [panel makeKeyAndOrderFront:nil];
    [panel reloadData];
    panel.currentPreviewItemIndex = 0;
}
- (void)alert:(NSString *)title detail:(NSString *)detail {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = detail ?: @"";
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)prompt:(NSString *)title
       initial:(NSString *)initial
        accept:(NSString *)accept
    completion:(void (^)(NSString *))completion {
    promptForText(self.window, title, nil, initial, accept, completion);
}
@end
