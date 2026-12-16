#import "mac.hpp"

@implementation App {
    std::shared_ptr<Progress> _progress;
    std::vector<const Directory *> _back, _forward;
    dispatch_queue_t _scans;
    uint64_t _skipped;
    NSURL *_undoSource, *_undoDest;
    dev_t _undoDevice;
    ino_t _undoInode, _undoParentInode;
    NSWindow *_preferences;
    NSPanel *_about;
    Settings _settings;
    NSImageView *_logo;
    dispatch_queue_t _logQueue;
    std::atomic<bool> _logging;
    ViewState _resuming;
}
- (void)about:(id)sender {
    if (!_about) {
        _about = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 280, 194)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                      NSWindowStyleMaskFullSizeContentView
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
        _about.title = @"About Spiral";
        _about.titleVisibility = NSWindowTitleHidden;
        _about.titlebarAppearsTransparent = YES;
        _about.releasedWhenClosed = NO;
        NSImageView *logo = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
        NSTextField *caption = [NSTextField labelWithString:@"Analyze disk space"];
        caption.font = [NSFont systemFontOfSize:15 weight:NSFontWeightMedium];
        NSStackView *stack = [NSStackView stackViewWithViews:@[ logo, caption ]];
        stack.orientation = NSUserInterfaceLayoutOrientationVertical;
        stack.alignment = NSLayoutAttributeCenterX;
        stack.spacing = 10;
        stack.translatesAutoresizingMaskIntoConstraints = NO;
        [_about.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [logo.widthAnchor constraintEqualToConstant:90], [logo.heightAnchor constraintEqualToConstant:90],
            [stack.centerXAnchor constraintEqualToAnchor:_about.contentView.centerXAnchor],
            [stack.centerYAnchor constraintEqualToAnchor:_about.contentView.centerYAnchor]
        ]];
        [_about center];
    }
    [_about makeKeyAndOrderFront:nil];
}
- (void)menus {
    NSMenu *bar = [NSMenu new];
    NSMenu * (^section)(NSString *) = ^NSMenu *(NSString *name) {
        NSMenuItem *item = [NSMenuItem new];
        [bar addItem:item];
        return item.submenu = [[NSMenu alloc] initWithTitle:name];
    };
    NSMenu *app = section(@"Spiral");
    command(app, @"About Spiral", @selector(about:), @"", self);
    command(app, @"Settings…", @selector(settings:), @",", self);
    [app addItem:NSMenuItem.separatorItem];
    command(app, @"Hide Spiral", @selector(hide:), @"h", NSApp);
    command(app, @"Quit Spiral", @selector(terminate:), @"q", NSApp);
    NSMenu *file = section(@"File");
    command(file, @"Open Folder…", @selector(pick:), @"o", self);
    command(file, @"Scan Home Folder", @selector(home:), @"", self);
    command(file, @"Scan Startup Disk", @selector(disk:), @"", self);
    command(file, @"Rescan", @selector(refresh:), @"r", self);
    command(file, @"Full Rescan", @selector(fullRefresh:), @"r", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    command(file, @"Stop Scan", @selector(stop:), @".", self);
    [file addItem:NSMenuItem.separatorItem];
    command(file, @"Quick Look", @selector(preview:), @"", self);
    command(file, @"Show in Finder", @selector(reveal:), @"f", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagShift;
    command(file, @"Move to Trash…", @selector(trash:), @"\b", self);
    [file addItem:NSMenuItem.separatorItem];
    command(file, @"Close Window", @selector(performClose:), @"w", nil);
    NSMenu *edit = section(@"Edit");
    command(edit, @"Undo Move to Trash", @selector(undoAction:), @"z", self);
    command(edit, @"Cut", @selector(cut:), @"x", nil);
    command(edit, @"Copy", @selector(copy:), @"c", nil);
    command(edit, @"Paste", @selector(paste:), @"v", nil);
    command(edit, @"Select All", @selector(selectAll:), @"a", nil);
    [edit addItem:NSMenuItem.separatorItem];
    command(edit, @"Copy Path", @selector(copyPath:), @"c", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagOption;
    command(edit, @"Find…", @selector(find:), @"f", self);
    NSMenu *view = section(@"View");
    self.overlays = [NSMenu new];
    for (NSUInteger i = 0; i < std::size(palettes); ++i) {
        auto *item = command(self.overlays, @(palettes[i].title), @selector(overlay:), @(i + 1).stringValue, self);
        item.tag = i;
        item.toolTip = @(palettes[i].help);
    }
    NSMenuItem *colors = [view addItemWithTitle:@"Color By" action:nil keyEquivalent:@""];
    colors.image = symbol(@"paintpalette");
    colors.submenu = self.overlays;
    command(view, @"Toggle Sidebar", @selector(sidebar:), @"s", self).keyEquivalentModifierMask =
        NSEventModifierFlagCommand | NSEventModifierFlagControl;
    NSMenu *go = section(@"Go");
    command(go, @"Back", @selector(back:), @"[", self);
    command(go, @"Forward", @selector(forward:), @"]", self);
    command(go, @"Scan Root", @selector(root:), @"", self);
    command(go, @"Show Containing Folder", @selector(showContainer:), @"", self);
    command(go, @"Enclosing Folder", @selector(up:),
            [NSString stringWithFormat:@"%C", (unichar)NSUpArrowFunctionKey], self);
    NSMenu *win = section(@"Window");
    command(win, @"Minimize", @selector(performMiniaturize:), @"m", nil);
    command(win, @"Zoom", @selector(performZoom:), @"", nil);
    NSApp.windowsMenu = win;
    NSApp.mainMenu = bar;
}
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults registerDefaults:@{@"Logging" : @NO, @"Workers" : @0, @"Overlay" : @0}];
    _settings.workers = (unsigned)std::clamp<NSInteger>([defaults integerForKey:@"Workers"], 0, 32);
    _settings.overlay = mode = static_cast<Overlay>(
        std::clamp<NSInteger>([defaults integerForKey:@"Overlay"], 0, std::size(palettes) - 1));
    _logging = _settings.logging = [defaults boolForKey:@"Logging"];
    _scans = dispatch_queue_create("io.spiral.scan", DISPATCH_QUEUE_SERIAL);
    _logQueue = dispatch_queue_create("io.spiral.log", DISPATCH_QUEUE_SERIAL);
    [self menus];
    self.table = [[FileTable alloc] initWithFrame:NSZeroRect];
    self.table.app = self;
    self.table.delegate = self;
    self.table.dataSource = self;
    self.table.headerView = nil;
    self.table.rowHeight = 27;
    self.table.style = NSTableViewStyleSourceList;
    [self.table setAccessibilityLabel:@"Files and storage usage"];
    self.table.intercellSpacing = NSMakeSize(0, 1);
    self.table.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"files"];
    col.minWidth = 100;
    [self.table addTableColumn:col];
    self.table.target = self;
    self.table.doubleAction = @selector(activateRow:);
    NSScrollView *scroll = [NSScrollView new];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    self.table.backgroundColor = NSColor.clearColor;
    scroll.documentView = self.table;
    NSViewController *list = [NSViewController new];
    NSView *sidebar = [NSView new];
    list.view = sidebar;
    self.search = [NSSearchField new];
    [self.search setAccessibilityLabel:@"Search files and folders"];
    self.search.placeholderString = @"Search files and folders";
    self.search.delegate = self;
    self.search.toolTip = native(searchHint);
    self.panels = [NSSegmentedControl segmentedControlWithLabels:@[ @"Folder", @"Largest", @"Types" ]
                                                    trackingMode:NSSegmentSwitchTrackingSelectOne
                                                          target:self
                                                          action:@selector(panelChanged:)];
    self.panels.selectedSegment = 0;
    self.panels.segmentDistribution = NSSegmentDistributionFillEqually;
    self.panels.controlSize = NSControlSizeRegular;
    [self.panels setToolTip:@"Immediate contents, sorted by space on disk" forSegment:0];
    [self.panels setToolTip:@"Largest files in this folder and all subfolders" forSegment:1];
    [self.panels setToolTip:@"Space used by extension. Select to highlight, double-click to browse files."
                 forSegment:2];
    self.listSummary = [NSTextField labelWithString:@""];
    self.listSummary.font = [NSFont systemFontOfSize:11];
    self.listSummary.textColor = NSColor.secondaryLabelColor;
    self.listSummary.alignment = NSTextAlignmentCenter;
    self.listSummary.lineBreakMode = NSLineBreakByTruncatingTail;
    for (NSView *v in @[ self.search, self.panels, scroll, self.listSummary ]) {
        [sidebar addSubview:v];
        v.translatesAutoresizingMaskIntoConstraints = NO;
        CGFloat inset = v == scroll ? 0 : 12;
        [v.leadingAnchor constraintEqualToAnchor:sidebar.leadingAnchor constant:inset].active = YES;
        [v.trailingAnchor constraintEqualToAnchor:sidebar.trailingAnchor constant:-inset].active = YES;
    }
    [NSLayoutConstraint activateConstraints:@[
        [self.search.topAnchor constraintEqualToAnchor:sidebar.safeAreaLayoutGuide.topAnchor constant:10],
        [self.panels.topAnchor constraintEqualToAnchor:self.search.bottomAnchor constant:9],
        [scroll.topAnchor constraintEqualToAnchor:self.panels.bottomAnchor constant:8],
        [self.listSummary.topAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:7],
        [self.listSummary.bottomAnchor constraintEqualToAnchor:sidebar.bottomAnchor constant:-9]
    ]];
    self.map = [[MapView alloc] initWithFrame:NSMakeRect(0, 0, 700, 540)];
    self.map.app = self;
    self.map.wantsLayer = YES;

    NSViewController *canvas = [NSViewController new];
    NSView *content = [NSView new];
    canvas.view = content;
    NSView *strip = [NSView new];
    self.status = strip;
    [content addSubview:self.map];
    self.map.layer.cornerRadius = 11;
    self.map.layer.cornerCurve = kCACornerCurveContinuous;
    self.map.layer.masksToBounds = YES;
    [content addSubview:self.status];
    self.map.translatesAutoresizingMaskIntoConstraints = NO;
    self.status.translatesAutoresizingMaskIntoConstraints = NO;
    self.location = [NSTextField labelWithString:@""];
    self.detail = [NSTextField labelWithString:@""];
    self.location.lineBreakMode = NSLineBreakByTruncatingMiddle;
    self.location.usesSingleLineMode = YES;
    self.location.font = [NSFont systemFontOfSize:11];
    self.detail.usesSingleLineMode = YES;
    self.detail.lineBreakMode = NSLineBreakByTruncatingMiddle;
    self.detail.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    self.detail.textColor = NSColor.secondaryLabelColor;
    [self.location setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                            forOrientation:NSLayoutConstraintOrientationHorizontal];
    for (NSView *v in @[ self.location, self.detail ]) {
        [strip addSubview:v];
        v.translatesAutoresizingMaskIntoConstraints = NO;
    }
    NSLayoutGuide *safe = content.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.map.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6],
        [self.map.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [self.map.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [self.map.bottomAnchor constraintEqualToAnchor:self.status.topAnchor],
        [self.status.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-2],
        [self.status.leadingAnchor constraintEqualToAnchor:self.map.leadingAnchor],
        [self.status.trailingAnchor constraintEqualToAnchor:self.map.trailingAnchor],
        [self.status.heightAnchor constraintEqualToConstant:30],
        [self.location.leadingAnchor constraintEqualToAnchor:strip.leadingAnchor constant:6],
        [self.location.centerYAnchor constraintEqualToAnchor:strip.centerYAnchor],
        [self.location.trailingAnchor constraintLessThanOrEqualToAnchor:self.detail.leadingAnchor constant:-10],
        [self.detail.trailingAnchor constraintEqualToAnchor:strip.trailingAnchor constant:-6],
        [self.detail.centerYAnchor constraintEqualToAnchor:strip.centerYAnchor]
    ]];
    self.split = [NSSplitViewController new];
    NSSplitViewItem *side = [NSSplitViewItem sidebarWithViewController:list];
    side.minimumThickness = 237;
    side.maximumThickness = 480;
    side.preferredThicknessFraction = .285;
    [self.split addSplitViewItem:side];
    NSSplitViewItem *overview = [NSSplitViewItem splitViewItemWithViewController:canvas];
    if (@available(macOS 26.0, *)) overview.automaticallyAdjustsSafeAreaInsets = YES;
    [self.split addSplitViewItem:overview];
    self.window = [[BrowserWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 1120, 706)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                            NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.window.contentViewController = self.split;
    [self.window setContentSize:NSMakeSize(1120, 706)];
    self.window.minSize = NSMakeSize(650, 390);
    self.window.releasedWhenClosed = NO;
    self.window.delegate = self;
    self.window.title = @"Spiral";
    self.window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    self.window.titlebarAppearsTransparent = YES;
    self.window.toolbarStyle = NSWindowToolbarStyleUnified;
    NSToolbar *bar = [[NSToolbar alloc] initWithIdentifier:@"Spiral"];
    bar.delegate = self;
    bar.displayMode = NSToolbarDisplayModeIconOnly;
    bar.allowsUserCustomization = YES;
    bar.autosavesConfiguration = YES;
    self.window.toolbar = bar;
    [self.window center];
    [self.window setFrameAutosaveName:@"Spiral"];
    self.choose = [NSButton buttonWithTitle:@"Open Folder…" target:self action:@selector(pick:)];
    _logo = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    [_logo setAccessibilityElement:NO];
    [self.map addSubview:_logo];
    _logo.translatesAutoresizingMaskIntoConstraints = NO;
    self.choose.toolTip = @"Choose a folder to measure its files and map their allocated space (⌘O).";
    self.spinner = [NSProgressIndicator new];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.displayedWhenStopped = NO;
    self.empty = [NSTextField labelWithString:@"No allocated files"];
    self.empty.textColor = NSColor.secondaryLabelColor;
    for (NSView *v in @[ self.choose, self.spinner, self.empty ]) {
        [self.map addSubview:v];
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[
            [v.centerXAnchor constraintEqualToAnchor:self.map.centerXAnchor],
            [v.centerYAnchor constraintEqualToAnchor:self.map.centerYAnchor constant:v == self.choose ? 43 : 0]
        ]];
    }
    [NSLayoutConstraint activateConstraints:@[
        [_logo.widthAnchor constraintEqualToConstant:82], [_logo.heightAnchor constraintEqualToConstant:82],
        [_logo.centerXAnchor constraintEqualToAnchor:self.map.centerXAnchor],
        [_logo.bottomAnchor constraintEqualToAnchor:self.choose.topAnchor constant:-8]
    ]];
    NSButton *home = [NSButton buttonWithTitle:@"Home Folder"
                                         image:symbol(@"house")
                                        target:self
                                        action:@selector(home:)];
    NSButton *disk = [NSButton buttonWithTitle:@"Startup Disk"
                                         image:symbol(@"internaldrive")
                                        target:self
                                        action:@selector(disk:)];
    home.toolTip = @"Scan your home folder, including hidden files.";
    disk.toolTip = @"Scan the writable Data volume. Protected items may be skipped.";
    for (NSButton *button in @[ home, disk ]) {
        button.controlSize = NSControlSizeSmall;
        button.bezelStyle = NSBezelStyleInline;
    }
    self.shortcuts = [NSStackView stackViewWithViews:@[ home, disk ]];
    self.shortcuts.translatesAutoresizingMaskIntoConstraints = NO;
    [self.map addSubview:self.shortcuts];
    [self.shortcuts.topAnchor constraintEqualToAnchor:self.choose.bottomAnchor constant:12].active = YES;
    [self.shortcuts.centerXAnchor constraintEqualToAnchor:self.map.centerXAnchor].active = YES;
    self.choose.controlSize = NSControlSizeLarge;
    self.choose.bezelColor = NSColor.controlAccentColor;
    self.cancel = [NSButton buttonWithTitle:@"Stop Scan" target:self action:@selector(stop:)];
    [self.map addSubview:self.cancel];
    self.cancel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.cancel.centerXAnchor constraintEqualToAnchor:self.map.centerXAnchor].active = YES;
    [self.cancel.topAnchor constraintEqualToAnchor:self.spinner.bottomAnchor constant:15].active = YES;
    self.cancel.hidden = self.status.hidden = self.empty.hidden = YES;
    self.split.splitViewItems.firstObject.collapsed = YES;
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    if (self.rootURL)
        [self start:self.rootURL];
    else if (args.count > 1 && ![args[1] hasPrefix:@"-"])
        [self start:[NSURL fileURLWithPath:args[1]]];
}
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    if (urls.firstObject && self.window)
        [self start:urls.firstObject];
    else
        self.rootURL = urls.firstObject;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    [self.window makeKeyAndOrderFront:nil];
    return YES;
}
- (BOOL)windowShouldClose:(NSWindow *)window {
    return !self.moving;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    return self.moving ? NSTerminateCancel : NSTerminateNow;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    return YES;
}
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)bar {
    return @[
        NSToolbarToggleSidebarItemIdentifier, @"open", NSToolbarSidebarTrackingSeparatorItemIdentifier, @"back",
        @"forward", @"up", NSToolbarFlexibleSpaceItemIdentifier, @"color", @"refresh", @"trash"
    ];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)bar {
    return [self toolbarDefaultItemIdentifiers:bar];
}
- (NSToolbarItem *)toolbar:(NSToolbar *)bar
        itemForItemIdentifier:(NSString *)ident
    willBeInsertedIntoToolbar:(BOOL)flag {
    NSArray *spec = @{
        @"open" : @[
            @"Open Folder", @"folder.badge.plus", @"Choose a folder to scan (⌘O).",
            NSStringFromSelector(@selector(pick:))
        ],
        @"back" : @[ @"Back", @"chevron.left", @"Go back (⌘[).", NSStringFromSelector(@selector(back:)) ],
        @"forward" :
            @[ @"Forward", @"chevron.right", @"Go forward (⌘]).", NSStringFromSelector(@selector(forward:)) ],
        @"up" : @[
            @"Enclosing Folder", @"arrow.up", @"Move up one level within this scan (⌘↑).",
            NSStringFromSelector(@selector(up:))
        ],
        @"refresh" : @[
            @"Rescan", @"arrow.clockwise", @"Measure this folder again (⌘R).",
            NSStringFromSelector(@selector(refresh:))
        ],
        @"trash" : @[
            @"Move to Trash", @"trash", @"Move the selected item to Trash (⌘⌫).",
            NSStringFromSelector(@selector(trash:))
        ]
    }[ident];
    if ([ident isEqual:@"color"]) {
        NSMenuToolbarItem *item = [[NSMenuToolbarItem alloc] initWithItemIdentifier:ident];
        item.label = @"Color By";
        item.image = symbol(@"paintpalette");
        item.toolTip = @"Choose a color palette (⌘1–6).";
        item.menu = self.overlays.copy;
        item.showsIndicator = YES;
        return item;
    }
    if (!spec) return nil;
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:ident];
    item.label = spec[0];
    item.image = symbol(spec[1]);
    item.toolTip = spec[2];
    item.action = NSSelectorFromString(spec[3]);
    item.target = self;
    return item;
}
- (void)home:(id)sender {
    [self start:NSFileManager.defaultManager.homeDirectoryForCurrentUser];
}
- (void)disk:(id)sender {
    [self start:[NSURL fileURLWithPath:@"/" isDirectory:YES]];
}
- (void)fullRefresh:(id)sender {
    if (self.moving) return;
    if (snapshot) snapshot->needsFullScan = true;
    [self refresh:nil];
}
- (void)pick:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.prompt = @"Scan";
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse r) {
                      if (r == NSModalResponseOK) [self start:panel.URL];
                  }];
}
- (void)record:(NSString *)event detail:(NSString *)detail {
    if (!_settings.logging) return;
    dispatch_async(_logQueue, ^{
        logEvent(self->_logging.load(), event.UTF8String, detail.UTF8String ?: "");
    });
}
- (void)error:(NSString *)text {
    [self record:@"error" detail:@""];
    NSAlert *alert = [NSAlert new];
    alert.messageText = text;
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)start:(NSURL *)url {
    if (self.moving || !url.isFileURL || !url.fileSystemRepresentation) return;
    url = url.URLByStandardizingPath.URLByResolvingSymlinksInPath;
    if ([url.path isEqualToString:@"/"] &&
        [NSFileManager.defaultManager fileExistsAtPath:@"/System/Volumes/Data/Users"])
        url = [NSURL fileURLWithPath:@"/System/Volumes/Data" isDirectory:YES];
    BOOL reuse = folder && [self.rootURL.path isEqualToString:url.path];
    if (reuse)
        _resuming = ViewState(*snapshot, *folder, {owner, selection});
    else if (_resuming.rootPath != url.fileSystemRepresentation)
        _resuming = {};
    ViewState restore = _resuming;
    _back.clear();
    _forward.clear();
    if (restore.rootPath.empty()) {
        self.panels.selectedSegment = 0;
        self.search.stringValue = @"";
    }
    if (_progress) {
        _progress->cancel = true;
        [self record:@"scan-cancel" detail:@""];
    }
    [self.timer invalidate];
    self.rootURL = url;
    auto progress = std::make_shared<Progress>();
    _progress = progress;
    std::string path = url.fileSystemRepresentation;
    folder = owner = nullptr;
    selection = nullptr;
    [self updatePreview];
    [self rebuildList];
    __block auto old = std::move(snapshot);
    self.cancel.hidden = NO;
    self.status.hidden = YES;
    [self.map invalidateMap];
    [self.window.toolbar validateVisibleItems];
    self.shortcuts.hidden = _logo.hidden = self.choose.hidden = YES;
    self.empty.hidden = YES;
    [self.spinner startAnimation:nil];
    self.window.representedURL = url;
    self.window.title =
        [url.path isEqualToString:@"/System/Volumes/Data"] ? @"Startup Disk" : url.lastPathComponent;
    self.window.subtitle = @"Scanning…";
    self.timer = [NSTimer scheduledTimerWithTimeInterval:.25
                                                 repeats:YES
                                                   block:^(NSTimer *) {
                                                       self.window.subtitle = [NSString
                                                           stringWithFormat:@"Scanning · %@ items",
                                                                            number(progress->entries.load())];
                                                   }];
    [self record:reuse ? @"reindex-start" : @"scan-start" detail:@""];
    unsigned workers = _settings.workers;
    auto start = std::chrono::steady_clock::now();
    dispatch_async(_scans, ^{
        @autoreleasepool {
            std::shared_ptr<Scan> result;
            try {
                if (reuse)
                    result = reindex(std::move(old), *progress, workers);
                else {
                    old.reset();
                    if (!progress->cancel) result = scan(path, *progress, workers);
                }
            } catch (const std::exception &e) {
                result = std::make_shared<Scan>();
                result->error = e.what();
            }
            if (progress->cancel) result.reset();
            auto ms =
                std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start)
                    .count();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_progress != progress) return;
                self->_progress.reset();
                [self.timer invalidate];
                self.timer = nil;
                [self.spinner stopAnimation:nil];
                self.cancel.hidden = YES;
                if (progress->cancel || !result->error.empty()) {
                    self.window.subtitle = progress->cancel ? @"Scan stopped" : @"";
                    self.shortcuts.hidden = self->_logo.hidden = self.choose.hidden = NO;
                    self.split.splitViewItems.firstObject.collapsed = YES;
                    [self.window.toolbar validateVisibleItems];
                    if (!progress->cancel) [self error:native(result->error)];
                    return;
                }
                [self record:@"indexed"
                      detail:[NSString stringWithFormat:@"%@ · %lld ms · %@ entries read · %@ skipped",
                                                        native(result->strategy), (long long)ms,
                                                        number(progress->entries), number(progress->skipped)]];
                self->snapshot = result;
                self->_resuming = {};
                self->folder = restore.folder(*result);
                self->_skipped = result->skipped;
                if (!reuse) self.split.splitViewItems.firstObject.collapsed = NO;
                self->colorTime = time(nullptr);
                [self showFolder];
                auto item = restore.selection(*result);
                if (item.entry) [self selectOwner:item.owner entry:item.entry];
            });
        }
    });
}
- (void)showFolder {
    selection = nullptr;
    [self updatePreview];
    owner = nullptr;
    self.status.hidden = NO;
    [self rebuildList];
    [self describe:nullptr entry:nullptr];
    [self.map invalidateMap];
    NSURL *url = [NSURL fileURLWithPath:native(pathOf(*snapshot, *folder))];
    self.window.title =
        [url.path isEqualToString:@"/System/Volumes/Data"] ? @"Startup Disk" : url.lastPathComponent;
    self.window.representedURL = url;
    [self record:@"view-folder" detail:@""];
    NSString *detail =
        [NSString stringWithFormat:@"%@ · %@ %@", sizeText(folder->bytes), number(folder->descendants),
                                   folder->descendants == 1 ? @"item" : @"items"];
    self.window.subtitle = _skipped ? [detail stringByAppendingFormat:@" · %@ unread", number(_skipped)] : detail;
    self.empty.stringValue = folder->unread          ? @"Couldn’t read this folder"
                             : folder->items.empty() ? @"No items to display"
                                                     : @"No allocated files";
    self.empty.hidden = folder->bytes != 0;
    [self.window.toolbar validateVisibleItems];
}
- (void)stop:(id)sender {
    if (_progress) {
        _progress->cancel = true;
        [self record:@"scan-cancel" detail:@""];
    }
}
- (void)cancelOperation:(id)sender {
    [self stop:sender];
}
- (void)refresh:(id)sender {
    if (self.rootURL && !_progress) [self start:self.rootURL];
}
- (void)sidebar:(id)sender {
    [self.split toggleSidebar:sender];
}
- (void)overlay:(NSMenuItem *)sender {
    [self applyPalette:static_cast<Overlay>(sender.tag)];
    [self record:@"overlay" detail:@(palette(mode).title)];
}
- (void)applyPalette:(Overlay)next {
    mode = next;
    colorTime = time(nullptr);
    [self.map refreshDescription];
    auto visible = [self.table rowsInRect:self.table.visibleRect];
    if (visible.length)
        [self.table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:visible]
                              columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    [self.map setNeedsDisplay:YES];
}
- (void)reloadRows {
    self.syncing = YES;
    [self.table reloadData];
    size_t row = listing.indexOf(selection, owner);
    if (highlight) {
        for (size_t i = 0; i < listing.size(); ++i)
            if (listing.type(i) == highlight) {
                row = i;
                break;
            }
    }
    if (row < listing.size()) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [self.table scrollRowToVisible:row];
    } else {
        [self.table deselectAll:nil];
        if (listing.size()) [self.table scrollRowToVisible:0];
    }
    self.syncing = NO;
    NSString *caption = @"";
    if (!listing.error().empty())
        caption = native(listing.error());
    else if (listing.busy())
        caption = @"Searching…";
    else if (folder && !listing.size())
        caption = folder->items.empty() ? @"No items" : @"No matches";
    else if (listing.size()) {
        if (listing.panel == Panel::Types)
            caption = [NSString
                stringWithFormat:@"%@ types · %@ files", number(listing.size()), number(listing.count())];
        else if (listing.size() < listing.count())
            caption =
                [NSString stringWithFormat:@"Largest %@ of %@", number(listing.size()), number(listing.count())];
        else {
            caption = [NSString
                stringWithFormat:@"%@ %@", number(listing.size()), listing.size() == 1 ? @"item" : @"items"];
            if (snapshot->capacity)
                caption = [caption stringByAppendingFormat:@" · %@ free", sizeText(snapshot->available)];
        }
    }
    self.listSummary.stringValue = caption;
    self.listSummary.toolTip =
        folder && snapshot->capacity
            ? [NSString stringWithFormat:@"%@ available on a %@ volume at the last scan.",
                                         sizeText(snapshot->available), sizeText(snapshot->capacity)]
            : nil;
}
- (void)rebuildList {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(rebuildList) object:nil];
    [self.resultsTimer invalidate];
    self.resultsTimer = nil;
    highlight = nullptr;
    listing.begin(folder, static_cast<Panel>(self.panels.selectedSegment), self.search.stringValue.UTF8String);
    [self reloadRows];
    if (listing.busy()) {
        self.resultsTimer = [NSTimer scheduledTimerWithTimeInterval:.025
                                                            repeats:YES
                                                              block:^(NSTimer *timer) {
                                                                  if (!self->listing.finish()) return;
                                                                  [timer invalidate];
                                                                  self.resultsTimer = nil;
                                                                  [self reloadRows];
                                                              }];
    }
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self selectOwner:nullptr entry:nullptr];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(rebuildList) object:nil];
    [self performSelector:@selector(rebuildList) withObject:nil afterDelay:.055];
}
- (void)panelChanged:(id)sender {
    [self selectOwner:nullptr entry:nullptr];
    [self rebuildList];
}
- (void)find:(id)sender {
    self.split.splitViewItems.firstObject.collapsed = NO;
    [self.window makeFirstResponder:self.search];
    [self.search selectText:nil];
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t {
    return listing.size();
}
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    if (!folder || row < 0 || size_t(row) >= listing.size()) return nil;
    UsageCell *cell = [t makeViewWithIdentifier:@"row" owner:self];
    if (!cell) {
        cell = [UsageCell new];
        cell.identifier = @"row";
        NSImageView *icon = [NSImageView new];
        NSTextField *name = [NSTextField labelWithString:@""];
        NSTextField *size = [NSTextField labelWithString:@""];
        name.font = [NSFont systemFontOfSize:12];
        name.lineBreakMode = NSLineBreakByTruncatingMiddle;
        name.usesSingleLineMode = YES;
        size.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
        size.textColor = NSColor.secondaryLabelColor;
        [size setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
        for (NSView *v in @[ icon, name, size ]) {
            [cell addSubview:v];
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [v.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor constant:-1].active = YES;
        }
        cell.imageView = icon;
        cell.textField = name;
        name.textColor = NSColor.labelColor;
        cell.amount = size;
        [NSLayoutConstraint activateConstraints:@[
            [icon.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:1],
            [icon.widthAnchor constraintEqualToConstant:16],
            [name.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:6],
            [name.trailingAnchor constraintLessThanOrEqualToAnchor:size.leadingAnchor constant:-6],
            [size.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-3]
        ]];
    }
    uint64_t bytes;
    if (auto *type = listing.type(row)) {
        NSString *suffix =
            type->suffix.empty() ? @"No extension" : [@"." stringByAppendingString:native(type->suffix)];
        cell.textField.stringValue = [NSString stringWithFormat:@"%@  ·  %@", suffix, number(type->count)];
        cell.imageView.image = symbol(@"square.fill");
        cell.ink = rgb(type->color);
        cell.toolTip =
            [NSString stringWithFormat:@"%@ · %@ files · %@ of this folder\nDouble-click to list files.", suffix,
                                       number(type->count), share(type->bytes, folder->bytes)];
        bytes = type->bytes;
    } else {
        auto [d, e] = listing.at(row);
        cell.textField.stringValue = native(d->name(*e));
        cell.imageView.image =
            symbol(e->folder ? (e->folder->unread ? @"folder.badge.questionmark" : @"folder.fill") : @"doc.fill");
        cell.ink = e->folder && mode == Overlay::Kind ? NSColor.controlAccentColor
                                                      : rgb(colorOf(*d, *e, mode, colorTime, folder));
        cell.toolTip = [self tip:d entry:e];
        bytes = e->bytes;
    }
    cell.fraction = folder->bytes ? double(bytes) / folder->bytes : 0;
    if ([[t.effectiveAppearance
            bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]]
            isEqual:NSAppearanceNameDarkAqua]) {
        cell.ink = [cell.ink blendedColorWithFraction:.28 ofColor:NSColor.whiteColor] ?: cell.ink;
    }
    cell.imageView.contentTintColor = cell.ink;
    cell.amount.stringValue = sizeText(bytes);
    [cell setNeedsDisplay:YES];
    return cell;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    if (self.syncing) return;
    NSInteger row = self.table.selectedRow;
    if (auto *type = listing.type(row)) {
        selection = nullptr;
        [self updatePreview];
        owner = nullptr;
        highlight = type;
        [self describe:nullptr entry:nullptr];
        [self.map setNeedsDisplay:YES];
        [self.window.toolbar validateVisibleItems];
        return;
    }
    auto item = listing.at(row);
    [self selectOwner:item.owner entry:item.entry];
}
- (void)describe:(const Directory *)d entry:(const Entry *)e {
    if (!folder) return;
    if (!e && highlight) {
        self.location.stringValue =
            highlight->suffix.empty() ? @"No extension" : [@"." stringByAppendingString:native(highlight->suffix)];
        self.detail.stringValue =
            [NSString stringWithFormat:@"%@ files · %@ · %@", number(highlight->count), sizeText(highlight->bytes),
                                       share(highlight->bytes, folder->bytes)];
    } else {
        self.location.stringValue = native(pathOf(*snapshot, d ? *d : *folder, e));
        self.detail.stringValue =
            e ? [NSString stringWithFormat:@"%@ · %@ · %@", native(overlayHint(*d, *e, mode, colorTime, folder)),
                                           sizeText(e->bytes), share(e->bytes, folder->bytes)]
              : @(palette(mode).title);
    }
    self.location.toolTip = self.location.stringValue;
    self.detail.toolTip = @(palette(mode).help);
}
- (void)selectOwner:(const Directory *)d entry:(const Entry *)e {
    if (highlight)
        [self.map setNeedsDisplay:YES];
    else if (selection != e) {
        [self.map redrawEntry:selection];
        [self.map redrawEntry:e];
    }
    selection = e;
    owner = d;
    [self updatePreview];
    highlight = nullptr;
    self.syncing = YES;
    size_t row = listing.indexOf(e, d);
    if (row < listing.size()) {
        [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [self.table scrollRowToVisible:row];
    } else
        [self.table deselectAll:nil];
    self.syncing = NO;
    [self describe:d entry:e];
    [self.window.toolbar validateVisibleItems];
}
- (NSString *)tip:(const Directory *)d entry:(const Entry *)e {
    NSString *date = @"Unknown";
    bool modified = mode == Overlay::Modified || mode == Overlay::Cleanup;
    uint32_t stamp = modified ? e->modified : e->accessed;
    if (stamp)
        date = [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:stamp]
                                              dateStyle:NSDateFormatterMediumStyle
                                              timeStyle:NSDateFormatterShortStyle];
    return [NSString stringWithFormat:@"%@\n%@ on disk%@ · %@\n%@ %@", native(pathOf(*snapshot, *d, e)),
                                      sizeText(e->bytes), e->linked ? @" (shared hard link)" : @"",
                                      native(overlayHint(*d, *e, mode, colorTime, folder)),
                                      modified ? (e->folder ? @"Latest file change:" : @"Modified:")
                                               : (e->folder ? @"Latest file access:" : @"Last access:"),
                                      date];
}
- (void)activateRow:(id)sender {
    if (self.moving) return;
    if (highlight) {
        self.panels.selectedSegment = int(Panel::Largest);
        self.search.stringValue = native(listing.drill(*highlight));
        [self panelChanged:nil];
    } else if (selection && selection->folder)
        [self enter:sender];
    else if (selection && owner != folder)
        [self showContainer:sender];
    else if (selection)
        [self reveal:sender];
}
- (void)visit:(const Directory *)d {
    folder = d;
    self.search.stringValue = @"";
    self.panels.selectedSegment = 0;
    [self showFolder];
}
- (void)navigate:(const Directory *)d {
    if (!d || self.moving) return;
    if (folder != d) {
        _back.push_back(folder);
        _forward.clear();
    }
    [self visit:d];
}
- (void)back:(id)sender {
    if (self.moving || _back.empty()) return;
    _forward.push_back(folder);
    auto *target = _back.back();
    _back.pop_back();
    [self visit:target];
}
- (void)forward:(id)sender {
    if (self.moving || _forward.empty()) return;
    _back.push_back(folder);
    auto *target = _forward.back();
    _forward.pop_back();
    [self visit:target];
}
- (void)root:(id)sender {
    if (snapshot) [self navigate:&snapshot->root];
}
- (void)showContainer:(id)sender {
    auto *e = selection;
    if (!e || self.moving) return;
    [self navigate:owner];
    [self selectOwner:folder entry:e];
}
- (void)enter:(id)sender {
    if (selection && selection->folder) [self navigate:selection->folder.get()];
}
- (void)up:(id)sender {
    if (self.moving || !folder || !folder->parent) return;
    auto *child = folder;
    [self navigate:folder->parent];
    for (const auto &e : folder->items)
        if (e.folder.get() == child) {
            [self selectOwner:folder entry:&e];
            break;
        }
}
- (void)updatePreview {
    if (!self.window.previewURL) return;
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (!selection || !panel.isVisible) {
        self.window.previewURL = nil;
        if (panel.isVisible) [panel orderOut:nil];
        return;
    }
    self.window.previewURL = [NSURL fileURLWithPath:native(pathOf(*snapshot, *owner, selection))];
    [panel reloadData];
}
- (void)preview:(id)sender {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (panel.isVisible) {
        self.window.previewURL = nil;
        [panel orderOut:nil];
        return;
    }
    if (!selection || self.moving) return;
    if (!stillMatches(*snapshot, *owner, *selection)) {
        [self error:@"The item changed since the scan. Rescan to update the list."];
        return;
    }
    self.window.previewURL = [NSURL fileURLWithPath:native(pathOf(*snapshot, *owner, selection))];
    [panel makeKeyAndOrderFront:nil];
    [panel reloadData];
}
- (void)reveal:(id)sender {
    if (!folder) return;
    NSURL *url = [NSURL fileURLWithPath:native(pathOf(*snapshot, owner ? *owner : *folder, selection))];
    [self record:@"reveal" detail:@""];
    [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ url ]];
}
- (void)copyPath:(id)sender {
    if (!folder) return;
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    NSString *path = native(pathOf(*snapshot, owner ? *owner : *folder, selection));
    [pb setString:path forType:NSPasteboardTypeString];
    [self record:@"copy-path" detail:@""];
}
- (NSMenu *)contextMenu {
    NSMenu *m = [NSMenu new];
    if (selection && selection->folder) command(m, @"Open Folder", @selector(enter:), @"", self);
    if (owner != folder) command(m, @"Show Containing Folder", @selector(showContainer:), @"", self);
    command(m, @"Quick Look", @selector(preview:), @"", self);
    command(m, @"Show in Finder", @selector(reveal:), @"", self);
    command(m, @"Copy Path", @selector(copyPath:), @"", self);
    [m addItem:NSMenuItem.separatorItem];
    command(m, @"Move to Trash…", @selector(trash:), @"", self);
    return m;
}
- (void)trash:(id)sender {
    if (!selection || self.moving || _progress) return;
    auto snap = snapshot;
    auto *d = owner;
    auto *e = selection;
    NSURL *src = [NSURL fileURLWithPath:native(pathOf(*snap, *d, e))];
    NSAlert *confirm = [NSAlert new];
    confirm.messageText = [NSString stringWithFormat:@"Move “%@” to the Trash?", src.lastPathComponent];
    confirm.informativeText = [NSString stringWithFormat:@"%@\n%@ on disk%@", src.path, sizeText(e->bytes),
                                                         e->folder ? @" · Includes enclosed items" : @""];
    if (containsLinks(*e))
        confirm.informativeText = [confirm.informativeText
            stringByAppendingString:@"\nHard links share storage. Moving this item may not free that space."];
    [confirm addButtonWithTitle:@"Cancel"];
    NSButton *yes = [confirm addButtonWithTitle:@"Move to Trash"];
    yes.hasDestructiveAction = YES;
    self.moving = YES;
    [confirm beginSheetModalForWindow:self.window
                    completionHandler:^(NSModalResponse r) {
                        if (r != NSAlertSecondButtonReturn || self->snapshot != snap) {
                            self.moving = NO;
                            [self.window.toolbar validateVisibleItems];
                            return;
                        }
                        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                            __block NSError *trashError = nil;
                            __block NSURL *trashed = nil;
                            __block BOOL matched = NO, ok = NO;
                            NSError *coordinationError = nil;
                            NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
                            [coordinator coordinateWritingItemAtURL:src
                                                            options:NSFileCoordinatorWritingForDeleting
                                                              error:&coordinationError
                                                         byAccessor:^(NSURL *url) {
                                                             if (![url.path isEqualToString:src.path] ||
                                                                 !stillMatches(*snap, *d, *e))
                                                                 return;
                                                             matched = YES;
                                                             ok = [NSFileManager.defaultManager
                                                                   trashItemAtURL:url
                                                                 resultingItemURL:&trashed
                                                                            error:&trashError];
                                                         }];
                            NSError *error = coordinationError ?: trashError;
                            struct stat st{};
                            BOOL undoable = ok && trashed && lstat(trashed.fileSystemRepresentation, &st) == 0 &&
                                            uint64_t(st.st_dev) == snap->device && st.st_ino == e->inode;
                            dispatch_async(dispatch_get_main_queue(), ^{
                                self.moving = NO;
                                if (ok) {
                                    self->_undoSource = undoable ? trashed : nil;
                                    self->_undoDest = src;
                                    self->_undoDevice = st.st_dev;
                                    self->_undoInode = st.st_ino;
                                    self->_undoParentInode = d->inode;
                                    [self record:@"trash" detail:@""];
                                    [self selectOwner:nullptr entry:nullptr];
                                    [self.map invalidateMap];
                                    bool linked = containsLinks(*e);
                                    self->listing.clear();
                                    self->highlight = nullptr;
                                    self->_back.clear();
                                    self->_forward.clear();
                                    if (linked) {
                                        snap->needsFullScan = true;
                                        [self refresh:nil];
                                    } else {
                                        auto *removed = removeEntry(*const_cast<Directory *>(d), e).release();
                                        if (removed)
                                            dispatch_async(self->_scans, ^{
                                                delete removed;
                                            });
                                        [self showFolder];
                                    }
                                } else
                                    [self error:error.localizedDescription
                                                    ?: (matched ? @"Couldn’t move the item to Trash."
                                                                : @"The item changed since the scan. Rescan "
                                                                  @"before moving it.")];
                            });
                        });
                    }];
}
- (void)undoAction:(id)sender {
    if (self.search.currentEditor)
        [self.search.currentEditor.undoManager undo];
    else
        [self restore:sender];
}
- (void)restore:(id)sender {
    if (!_undoSource || self.moving) return;
    NSURL *src = _undoSource, *dest = _undoDest;
    dev_t device = _undoDevice;
    ino_t inode = _undoInode, parentInode = _undoParentInode;
    self.moving = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        struct stat st;
        NSError *error = nil;
        BOOL matched = lstat(src.fileSystemRepresentation, &st) == 0 && st.st_dev == device && st.st_ino == inode;
        int from =
            open(src.URLByDeletingLastPathComponent.fileSystemRepresentation, O_SEARCH | O_CLOEXEC | O_NOFOLLOW);
        int to =
            open(dest.URLByDeletingLastPathComponent.fileSystemRepresentation, O_SEARCH | O_CLOEXEC | O_NOFOLLOW);
        struct stat parent{};
        matched = matched && from >= 0 && to >= 0 && fstat(to, &parent) == 0 && parent.st_dev == device &&
                  parent.st_ino == parentInode &&
                  fstatat(from, src.lastPathComponent.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0 &&
                  st.st_dev == device && st.st_ino == inode;
        BOOL ok = matched && renameatx_np(from, src.lastPathComponent.fileSystemRepresentation, to,
                                          dest.lastPathComponent.fileSystemRepresentation, RENAME_EXCL) == 0;
        if (!ok) error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        if (from >= 0) close(from);
        if (to >= 0) close(to);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.moving = NO;
            if (ok) {
                self->_undoSource = nil;
                [self record:@"restore" detail:@""];
                if (self->snapshot) self->snapshot->needsFullScan = true;
                [self refresh:nil];
            } else
                [self error:matched ? error.localizedDescription : @"The item in Trash has changed or moved."];
        });
    });
}
- (void)openLog:(id)sender {
    [self record:@"open-log" detail:@""];
    dispatch_async(_logQueue, ^{
        NSURL *url = [NSURL fileURLWithPath:native(logPath())];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![NSWorkspace.sharedWorkspace openURL:url]) [self error:@"No activity log is available yet."];
        });
    });
}
- (void)preferenceChanged:(NSControl *)sender {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (sender.tag == 1) {
        _settings.workers = ((NSPopUpButton *)sender).selectedItem.tag;
        [defaults setInteger:_settings.workers forKey:@"Workers"];
    } else if (sender.tag == 2) {
        _settings.overlay = static_cast<Overlay>(((NSPopUpButton *)sender).indexOfSelectedItem);
        [defaults setInteger:int(_settings.overlay) forKey:@"Overlay"];
        [self applyPalette:_settings.overlay];
    } else {
        bool enable = ((NSButton *)sender).state == NSControlStateValueOn;
        _logging = _settings.logging = enable;
        [defaults setBool:enable forKey:@"Logging"];
    }
    [self record:@"settings"
          detail:[NSString stringWithFormat:@"workers=%u overlay=%@ logging=%d", _settings.workers,
                                            @(palette(_settings.overlay).title), _settings.logging]];
}
- (void)settings:(id)sender {
    if (!_preferences) {
        _preferences = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 410, 196)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
        _preferences.title = @"Spiral Settings";
        _preferences.releasedWhenClosed = NO;
        NSPopUpButton *workers = [NSPopUpButton new], *overlays = [NSPopUpButton new];
        for (NSNumber *n in @[ @0, @1, @2, @4, @8, @16 ]) {
            [workers addItemWithTitle:n.intValue ? n.stringValue : @"Automatic"];
            workers.lastItem.tag = n.intValue;
        }
        [workers selectItemWithTag:_settings.workers];
        for (const auto &p : palettes) [overlays addItemWithTitle:@(p.title)];
        [overlays selectItemAtIndex:int(_settings.overlay)];
        workers.toolTip = @"Automatic uses up to eight workers. Applied on the next scan.";
        overlays.toolTip = @"Choose the color palette used when Spiral opens.";
        workers.tag = 1;
        overlays.tag = 2;
        for (NSControl *c in @[ workers, overlays ]) {
            c.target = self;
            c.action = @selector(preferenceChanged:);
        }
        NSButton *logs = [NSButton checkboxWithTitle:@"Record activity"
                                              target:self
                                              action:@selector(preferenceChanged:)];
        logs.state = _settings.logging ? NSControlStateValueOn : NSControlStateValueOff;
        logs.toolTip = @"Record local activity and timings without file names or paths. Logs rotate at 1 MB.";
        NSButton *open = [NSButton buttonWithTitle:@"Open Activity Log" target:self action:@selector(openLog:)];
        NSGridView *grid = [NSGridView gridViewWithViews:@[
            @[ [NSTextField labelWithString:@"Scan workers"], workers ],
            @[ [NSTextField labelWithString:@"Default palette"], overlays ],
            @[ [NSTextField labelWithString:@"Logging"], logs ], @[ [NSGridCell emptyContentView], open ]
        ]];
        [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
        [grid columnAtIndex:1].xPlacement = NSGridCellPlacementLeading;
        grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
        grid.rowSpacing = 11;
        grid.columnSpacing = 16;
        [_preferences.contentView addSubview:grid];
        grid.translatesAutoresizingMaskIntoConstraints = NO;
        [grid.centerXAnchor constraintEqualToAnchor:_preferences.contentView.centerXAnchor].active = YES;
        [grid.centerYAnchor constraintEqualToAnchor:_preferences.contentView.centerYAnchor].active = YES;
        [_preferences center];
    }
    [_preferences makeKeyAndOrderFront:nil];
}
- (BOOL)enabled:(SEL)a {
    if (self.moving && (a == @selector(up:) || a == @selector(back:) || a == @selector(forward:) ||
                        a == @selector(showContainer:) || a == @selector(root:) || a == @selector(enter:)))
        return NO;
    if (a == @selector(preview:)) return selection && !self.moving;
    if (a == @selector(back:)) return !_back.empty();
    if (a == @selector(forward:)) return !_forward.empty();
    if (a == @selector(root:)) return folder && folder->parent;
    if (a == @selector(showContainer:)) return selection && owner != folder;
    if (a == @selector(find:)) return folder != nullptr;
    if (a == @selector(undoAction:) && self.search.currentEditor)
        return self.search.currentEditor.undoManager.canUndo;
    if (a == @selector(restore:) || a == @selector(undoAction:)) return _undoSource && !self.moving && !_progress;
    if (a == @selector(trash:)) return selection && !self.moving && !self.search.currentEditor;
    if (a == @selector(refresh:) || a == @selector(fullRefresh:))
        return self.rootURL && !_progress && !self.moving;
    if (a == @selector(stop:)) return bool(_progress);
    if (a == @selector(up:)) return folder && folder->parent;
    if (a == @selector(enter:)) return selection && selection->folder;
    if (a == @selector(copyPath:) || a == @selector(reveal:)) return folder != nullptr;
    if (a == @selector(pick:) || a == @selector(home:) || a == @selector(disk:)) return !self.moving;
    return YES;
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(undoAction:))
        item.title = self.search.currentEditor ? @"Undo" : @"Undo Move to Trash";
    if (item.action == @selector(overlay:))
        item.state = item.tag == NSInteger(mode) ? NSControlStateValueOn : NSControlStateValueOff;
    return [self enabled:item.action];
}
- (BOOL)validateToolbarItem:(NSToolbarItem *)item {
    return [self enabled:item.action];
}
@end
