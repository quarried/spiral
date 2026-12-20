#import "storage/analyzer_private.hpp"

@implementation SPAnalyzer (Window)
- (void)buildWindow {
    self.table = [[SPStorageTable alloc] initWithFrame:NSZeroRect];
    self.table.app = self;
    self.table.delegate = self;
    self.table.dataSource = self;
    self.table.headerView = nil;
    self.table.rowHeight = 27;
    self.table.style = NSTableViewStyleInset;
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
    [self updateFilters];
    self.search.toolTip = native(searchHint);
    self.panels = [NSSegmentedControl segmentedControlWithLabels:@[ @"Folder", @"Largest", @"Types" ]
                                                    trackingMode:NSSegmentSwitchTrackingSelectOne
                                                          target:self
                                                          action:@selector(panelChanged:)];
    self.panels.selectedSegment = 0;
    self.panels.segmentDistribution = NSSegmentDistributionFillEqually;
    self.panels.controlSize = NSControlSizeRegular;
    [self.panels setToolTip:@"Immediate contents, sorted by the selected size measure" forSegment:0];
    [self.panels setToolTip:@"Largest files in this folder and all subfolders" forSegment:1];
    [self.panels
        setToolTip:@"Space used by extension. Select to highlight, double-click to isolate matching files."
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
    self.map = [[SPMapView alloc] initWithFrame:NSMakeRect(0, 0, 700, 540)];
    self.map.app = self;
    self.map.wantsLayer = YES;

    NSViewController *canvas = [NSViewController new];
    NSView *content = [NSView new];
    canvas.view = content;
    NSView *strip = [NSView new];
    self.status = strip;
    NSStackView *area = stack(@[ self.map, strip ], YES, 0);
    [content addSubview:area];
    area.translatesAutoresizingMaskIntoConstraints = NO;
    self.map.layer.cornerRadius = 11;
    self.map.layer.cornerCurve = kCACornerCurveContinuous;
    self.map.layer.masksToBounds = YES;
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
    NSButton *out = iconButton(@"minus.magnifyingglass", @"Zoom out (⌘−)", self, @selector(zoomMapOut:));
    NSButton *in = iconButton(@"plus.magnifyingglass", @"Zoom in (⌘+)", self, @selector(zoomMapIn:));
    self.zoomLevel = [NSButton buttonWithTitle:@"100%" target:self action:@selector(fitMap:)];
    self.zoomLevel.bezelStyle = NSBezelStyleInline;
    self.zoomLevel.controlSize = NSControlSizeSmall;
    self.zoomLevel.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightMedium];
    self.zoomLevel.toolTip = @"Fit the entire map and return to drilldown (⌘0 or Escape)";
    [self.zoomLevel setAccessibilityLabel:@"Fit Map"];
    [self.zoomLevel.widthAnchor constraintGreaterThanOrEqualToConstant:58].active = YES;
    self.zoomControls = stack(@[ out, self.zoomLevel, in ], NO, 5);
    self.zoomControls.hidden = YES;
    self.stopVerification = [NSButton buttonWithTitle:@"Stop Checking" target:self action:@selector(stop:)];
    self.stopVerification.controlSize = NSControlSizeSmall;
    self.stopVerification.toolTip = @"Stop before moving more items to Trash (⌘.).";
    self.stopVerification.hidden = YES;
    NSStackView *trailing = stack(@[ self.detail, self.zoomControls, self.stopVerification ], NO, 12);
    [self.detail setContentCompressionResistancePriority:360
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
    for (NSView *v in @[ self.location, trailing ]) {
        [strip addSubview:v];
        v.translatesAutoresizingMaskIntoConstraints = NO;
    }
    NSLayoutGuide *safe = content.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [area.topAnchor constraintEqualToAnchor:safe.topAnchor constant:6],
        [area.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:8],
        [area.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-8],
        [area.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-2],
        [self.status.heightAnchor constraintEqualToConstant:30],
        [self.location.leadingAnchor constraintEqualToAnchor:strip.leadingAnchor constant:6],
        [self.location.centerYAnchor constraintEqualToAnchor:strip.centerYAnchor],
        [self.location.trailingAnchor constraintLessThanOrEqualToAnchor:trailing.leadingAnchor constant:-10],
        [trailing.trailingAnchor constraintEqualToAnchor:strip.trailingAnchor constant:-6],
        [trailing.centerYAnchor constraintEqualToAnchor:strip.centerYAnchor]
    ]];
    self.split = [NSSplitViewController new];
    NSSplitViewItem *side = [NSSplitViewItem sidebarWithViewController:list];
    side.minimumThickness = 237;
    side.maximumThickness = 480;
    side.preferredThicknessFraction = .285;
    [self.split addSplitViewItem:side];
    NSSplitViewItem *overview = [NSSplitViewItem splitViewItemWithViewController:canvas];
    overview.minimumThickness = 272;
    if (@available(macOS 26.0, *)) overview.automaticallyAdjustsSafeAreaInsets = YES;
    [self.split addSplitViewItem:overview];
    self.window = [[SPAnalyzerWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 1120, 706)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                            NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.window.contentViewController = self.split;
    [self.window setContentSize:NSMakeSize(1120, 706)];
    self.window.minSize = NSMakeSize(650, 390);
    self.window.releasedWhenClosed = NO;
    self.window.acceptsMouseMovedEvents = YES;
    self.window.delegate = self;
    self.window.initialFirstResponder = self.map;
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
    NSImageView *logo = [NSImageView imageViewWithImage:NSApp.applicationIconImage];
    [logo setAccessibilityElement:NO];
    [logo.widthAnchor constraintEqualToConstant:92].active = YES;
    [logo.heightAnchor constraintEqualToConstant:92].active = YES;
    self.freeSpace = label(@"", 12, YES);
    self.freeSpace.alignment = NSTextAlignmentCenter;
    self.usage = [NSProgressIndicator new];
    self.usage.indeterminate = NO;
    self.usage.controlSize = NSControlSizeSmall;
    self.usage.maxValue = 1;
    [self.usage setAccessibilityLabel:@"Startup disk space used"];
    NSStackView *space = stack(@[ self.usage, self.freeSpace ], YES, 5);
    self.startup = [NSButton buttonWithTitle:@"Scan Startup Disk" target:self action:@selector(disk:)];
    self.startup.controlSize = NSControlSizeLarge;
    self.startup.keyEquivalent = @"\r";
    self.startup.toolTip = @"Measure the writable Data volume without downloading cloud-only items.";
    NSButton *home = [NSButton buttonWithTitle:@"Home Folder"
                                         image:symbol(@"house")
                                        target:self
                                        action:@selector(home:)];
    NSButton *choose = [NSButton buttonWithTitle:@"Scan Folder…"
                                           image:symbol(@"folder")
                                          target:self
                                          action:@selector(pick:)];
    home.toolTip = @"Measure your home folder, including hidden files.";
    choose.toolTip = @"Choose a folder or volume to scan (⌘O). You can also drop a folder here.";
    NSStackView *shortcuts = stack(@[ home, choose ], NO, 10);
    shortcuts.distribution = NSStackViewDistributionFillEqually;
    NSStackView *welcome = [NSStackView stackViewWithViews:@[ logo, space, self.startup, shortcuts ]];
    [self.startup.widthAnchor constraintEqualToAnchor:shortcuts.widthAnchor].active = YES;
    [space.widthAnchor constraintEqualToAnchor:shortcuts.widthAnchor].active = YES;
    welcome.orientation = NSUserInterfaceLayoutOrientationVertical;
    welcome.alignment = NSLayoutAttributeCenterX;
    welcome.spacing = 16;
    [welcome setCustomSpacing:10 afterView:self.startup];
    self.welcome = welcome;
    self.spinner = [NSProgressIndicator new];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.scanProgress = [NSProgressIndicator new];
    self.scanProgress.indeterminate = NO;
    self.scanProgress.controlSize = NSControlSizeSmall;
    [self.scanProgress setAccessibilityLabel:@"Scan progress"];
    auto *barWidth = [self.scanProgress.widthAnchor constraintEqualToConstant:240];
    barWidth.priority = NSLayoutPriorityDefaultLow;
    barWidth.active = YES;
    self.scanCount = [NSTextField labelWithString:@""];
    self.scanCount.font = [NSFont monospacedDigitSystemFontOfSize:15 weight:NSFontWeightMedium];
    [self.scanCount setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                             forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.scanDetail = [NSTextField labelWithString:@""];
    self.scanDetail.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    self.scanDetail.textColor = NSColor.secondaryLabelColor;
    self.cancel = [NSButton buttonWithTitle:@"Stop Scan" target:self action:@selector(stop:)];
    self.cancel.toolTip = @"Stop scanning (⌘. or Escape)";
    NSStackView *busy = [NSStackView
        stackViewWithViews:@[ self.scanCount, self.scanProgress, self.spinner, self.scanDetail, self.cancel ]];
    busy.orientation = NSUserInterfaceLayoutOrientationVertical;
    busy.alignment = NSLayoutAttributeCenterX;
    busy.spacing = 8;
    [busy setCustomSpacing:14 afterView:self.scanDetail];
    busy.hidden = YES;
    self.busy = busy;
    self.empty = label(@"No allocated files", 13, YES);
    for (NSView *v in @[ welcome, busy, self.empty ]) {
        [self.map addSubview:v];
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [v.centerXAnchor constraintEqualToAnchor:self.map.centerXAnchor].active = YES;
        [v.centerYAnchor constraintEqualToAnchor:self.map.centerYAnchor].active = YES;
    }
    [busy.widthAnchor constraintLessThanOrEqualToAnchor:self.map.widthAnchor constant:-16].active = YES;
    self.cancel.hidden = self.scanCount.hidden = self.status.hidden = self.empty.hidden = YES;
    self.window.tabbingMode = NSWindowTabbingModeDisallowed;
    [self showWelcome:YES];
}
- (void)showWelcome:(BOOL)visible {
    self.welcome.hidden = !visible;
    if (visible) {
        self.window.toolbar.visible = NO;
        auto disk = volumeSpace(startupDisk().fileSystemRepresentation);
        self.usage.superview.hidden = !disk.capacity;
        if (disk.capacity) {
            self.usage.doubleValue = 1 - double(disk.available) / disk.capacity;
            self.freeSpace.stringValue =
                [NSString stringWithFormat:@"%@ free of %@", sizeText(disk.available), sizeText(disk.capacity)];
            self.usage.toolTip = [NSString stringWithFormat:@"%@ used on the startup disk",
                                                            share(disk.capacity - disk.available, disk.capacity)];
        }
        self.split.splitViewItems.firstObject.collapsed = YES;
        [self.window makeFirstResponder:self.startup];
    } else {
        [self.window makeFirstResponder:self.map];
    }
}
@end

@implementation SPAnalyzerWindow
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
    return self.previewURL != nil;
}
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = self;
    panel.delegate = self;
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    if (panel.dataSource == self) panel.dataSource = nil;
    if (panel.delegate == self) panel.delegate = nil;
    self.previewURL = nil;
}
- (BOOL)previewPanel:(QLPreviewPanel *)panel handleEvent:(NSEvent *)event {
    if (event.type != NSEventTypeKeyDown || event.keyCode != 49 ||
        (event.modifierFlags &
         (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)))
        return NO;
    self.previewURL = nil;
    [panel orderOut:nil];
    return YES;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return self.previewURL ? 1 : 0;
}
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    return self.previewURL;
}
@end
