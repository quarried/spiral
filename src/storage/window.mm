#import "storage/analyzer_private.hpp"
#import "browser/drag.hpp"

@implementation SPAnalyzer (Window)
- (void)buildWindow {
    self.table = [[SPStorageTable alloc] initWithFrame:NSZeroRect];
    self.table.app = self;
    self.table.delegate = self;
    self.table.dataSource = self;
    self.table.headerView = nil;
    self.table.rowHeight = 27;
    self.table.style = NSTableViewStyleInset;
    configureFileDrag(self.table);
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
    self.map = [[SPMapView alloc] initWithFrame:NSMakeRect(0, 0, 700, 540)];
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
    NSStackView *trailing = stack(@[ self.detail, self.zoomControls ], NO, 12);
    [self.detail setContentCompressionResistancePriority:360
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
    for (NSView *v in @[ self.location, trailing ]) {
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
    self.window.tabbingMode = NSWindowTabbingModeDisallowed;
}
@end

@implementation SPAnalyzerWindow
- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel {
    return YES;
}
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = self;
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = nil;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel {
    return self.previewURL ? 1 : 0;
}
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)index {
    return self.previewURL;
}
@end
