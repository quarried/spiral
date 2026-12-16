#import "app/shortcuts.hpp"
#import "browser/workspace.hpp"
#import "browser/places.hpp"
#import "storage/analyzer.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *displayStart(NSString *path) {
    NSString *shortPath = path.stringByAbbreviatingWithTildeInPath;
    return [shortPath isEqual:@"~"] ? @"Home" : shortPath;
}

@interface SPPreferencesTabs : NSTabViewController
- (void)fit:(NSTabViewItem *)item;
@end

@implementation SPPreferencesTabs
- (void)fit:(NSTabViewItem *)item {
    NSWindow *window = self.view.window;
    NSView *grid = item.viewController.view.subviews.firstObject;
    if (!window || !grid) return;
    NSRect content =
        NSMakeRect(0, 0, MAX(612, ceil(grid.fittingSize.width) + 64), ceil(grid.fittingSize.height) + 48);
    NSRect frame = [window frameRectForContentRect:content];
    frame.origin.x = floor(NSMidX(window.frame) - NSWidth(frame) / 2);
    frame.origin.y = NSMaxY(window.frame) - NSHeight(frame);
    if (window.visible && window.screen) frame = [window constrainFrameRect:frame toScreen:window.screen];
    [window setFrame:frame display:window.visible];
}
- (void)tabView:(NSTabView *)tabView didSelectTabViewItem:(NSTabViewItem *)item {
    [super tabView:tabView didSelectTabViewItem:item];
    if (self.isViewLoaded) [self fit:item];
}
@end

@implementation SPApplication (Preferences)
- (void)applyAppearance {
    NSInteger choice = [prefs() integerForKey:@"Appearance"];
    NSApp.appearance = choice == 1   ? [NSAppearance appearanceNamed:NSAppearanceNameAqua]
                       : choice == 2 ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]
                                     : nil;
}
- (void)preference:(NSControl *)control {
    NSString *key = control.identifier;
    if ([control isKindOfClass:NSPopUpButton.class])
        setPreference(key, @(((NSPopUpButton *)control).indexOfSelectedItem));
    else if ([control isKindOfClass:NSSlider.class])
        setPreference(key, @(control.integerValue));
    else {
        BOOL checked = ((NSButton *)control).state == NSControlStateValueOn;
        setPreference(key, @(checked));
        if ([key isEqual:@"Restore"]) [self saveSession];
    }
}
- (void)chooseStart:(NSButton *)sender {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.directoryURL = directoryURL([[prefs() stringForKey:@"Start"] stringByExpandingTildeInPath]);
    [panel beginSheetModalForWindow:self.preferences
                  completionHandler:^(NSModalResponse response) {
                      if (response == NSModalResponseOK) {
                          sender.title = displayStart(panel.URL.path);
                          sender.toolTip = panel.URL.path;
                          [prefs() setObject:panel.URL.path forKey:@"Start"];
                      }
                  }];
}
- (void)customize:(id)sender {
    [self.preferences orderOut:nil];
    [self.current.window makeKeyAndOrderFront:nil];
    [self.current.window runToolbarCustomizationPalette:nil];
}
- (void)changeDefault:(NSButton *)sender {
    NSURL *current = [desktop() URLForApplicationToOpenContentType:UTTypeFolder];
    BOOL restoring = current && [[NSBundle bundleWithURL:current].bundleIdentifier
                                    isEqual:NSBundle.mainBundle.bundleIdentifier];
    NSURL *previous = [desktop()
        URLForApplicationWithBundleIdentifier:[prefs() stringForKey:@"PreviousBrowser"] ?: @"com.apple.finder"];
    NSURL *target = restoring ? previous ?: [desktop() URLForApplicationWithBundleIdentifier:@"com.apple.finder"]
                              : NSBundle.mainBundle.bundleURL;
    if (!target) {
        NSBeep();
        return;
    }
    NSAlert *confirm = [NSAlert new];
    NSString *name = target.lastPathComponent.stringByDeletingPathExtension;
    confirm.messageText = [NSString stringWithFormat:@"Open folders with %@?", name];
    confirm.informativeText = @"This changes the default app for folders in macOS. The desktop and some system "
                              @"commands still use Finder.";
    [confirm addButtonWithTitle:@"Cancel"];
    [confirm addButtonWithTitle:@"Change Default"];
    [confirm
        beginSheetModalForWindow:self.preferences
               completionHandler:^(NSModalResponse response) {
                   if (response != NSAlertSecondButtonReturn) return;
                   sender.enabled = NO;
                   [desktop()
                       setDefaultApplicationAtURL:target
                                toOpenContentType:UTTypeFolder
                                completionHandler:^(NSError *error) {
                                    dispatch_async(dispatch_get_main_queue(), ^{
                                        sender.enabled = YES;
                                        NSURL *chosen =
                                            [desktop() URLForApplicationToOpenContentType:UTTypeFolder];
                                        NSString *updated =
                                            chosen ? [NSBundle bundleWithURL:chosen].bundleIdentifier : nil;
                                        if (error ||
                                            ![updated isEqual:[NSBundle bundleWithURL:target].bundleIdentifier]) {
                                            NSAlert *alert = [NSAlert new];
                                            alert.messageText = @"The default folder app didn’t change";
                                            alert.informativeText = error.localizedDescription
                                                                        ?: @"macOS kept the current folder app.";
                                            [alert beginSheetModalForWindow:self.preferences
                                                          completionHandler:nil];
                                            return;
                                        }
                                        if (!restoring && current)
                                            [prefs() setObject:[NSBundle bundleWithURL:current].bundleIdentifier
                                                        forKey:@"PreviousBrowser"];
                                        sender.title = restoring ? @"Use Spiral…" : @"Restore Previous App…";
                                    });
                                }];
               }];
}
- (void)settingsSection:(NSString *)name {
    [self settings];
    NSTabViewController *tabs = (NSTabViewController *)self.preferences.contentViewController;
    for (NSTabViewItem *tab in tabs.tabViewItems)
        if ([tab.identifier isEqual:name]) tabs.selectedTabViewItemIndex = [tabs.tabViewItems indexOfObject:tab];
}
- (void)settings {
    if (self.preferences.visible) {
        [self.preferences makeKeyAndOrderFront:nil];
        return;
    }
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 498, 360)
                                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    self.preferences = window;
    window.title = @"Spiral Settings";
    window.releasedWhenClosed = NO;
    window.tabbingMode = NSWindowTabbingModeDisallowed;
    window.toolbarStyle = NSWindowToolbarStylePreference;
    SPPreferencesTabs *tabs = [SPPreferencesTabs new];
    tabs.tabStyle = NSTabViewControllerTabStyleToolbar;
    tabs.transitionOptions = NSViewControllerTransitionNone;
    tabs.canPropagateSelectedChildViewControllerTitle = NO;
    void (^section)(NSString *, NSString *, NSArray *) = ^(NSString *title, NSString *icon, NSArray *rows) {
        NSViewController *controller = [NSViewController new];
        controller.title = title;
        controller.view = [NSView new];
        NSTabViewItem *tab = [NSTabViewItem tabViewItemWithViewController:controller];
        tab.identifier = title;
        tab.label = title;
        tab.image = symbol(icon);
        for (NSArray *row in rows)
            for (NSView *control in row)
                if ([control isKindOfClass:NSTextField.class])
                    [control setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                                      forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSGridView *grid = [NSGridView gridViewWithViews:rows];
        grid.rowSpacing = 13;
        grid.columnSpacing = 15;
        grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
        for (NSUInteger i = 0; i < rows.count; ++i) {
            if (![rows[i][1] isKindOfClass:NSStackView.class]) continue;
            [grid rowAtIndex:i].rowAlignment = NSGridRowAlignmentNone;
            [grid rowAtIndex:i].yPlacement = NSGridCellPlacementTop;
        }
        [grid columnAtIndex:0].xPlacement =
            [title isEqual:@"Sidebar"] ? NSGridCellPlacementLeading : NSGridCellPlacementTrailing;
        [grid columnAtIndex:1].xPlacement = NSGridCellPlacementLeading;
        [controller.view addSubview:grid];
        grid.translatesAutoresizingMaskIntoConstraints = NO;
        [grid.topAnchor constraintEqualToAnchor:controller.view.topAnchor constant:24].active = YES;
        [grid.centerXAnchor constraintEqualToAnchor:controller.view.centerXAnchor].active = YES;
        [tabs addTabViewItem:tab];
    };
    NSArray * (^toggle)(NSString *, NSString *) = ^NSArray *(NSString *key, NSString *title) {
        NSButton *button = [NSButton checkboxWithTitle:title target:self action:@selector(preference:)];
        button.identifier = key;
        button.state = [prefs() boolForKey:key];
        return @[ NSGridCell.emptyContentView, button ];
    };
    NSArray * (^choices)(NSString *, NSString *, NSArray *) =
        ^NSArray *(NSString *key, NSString *title, NSArray *values) {
            NSPopUpButton *pop = [NSPopUpButton new];
            [pop addItemsWithTitles:values];
            [pop selectItemAtIndex:std::clamp<NSInteger>([prefs() integerForKey:key], 0, values.count - 1)];
            pop.identifier = key;
            pop.target = self;
            pop.action = @selector(preference:);
            return @[ label(title, 13), pop ];
        };
    NSButton *start = [NSButton buttonWithTitle:displayStart([prefs() stringForKey:@"Start"] ?: @"~")
                                         target:self
                                         action:@selector(chooseStart:)];
    start.toolTip = [[prefs() stringForKey:@"Start"] stringByExpandingTildeInPath];
    start.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [start.widthAnchor constraintLessThanOrEqualToConstant:225].active = YES;
    NSURL *current = [desktop() URLForApplicationToOpenContentType:UTTypeFolder];
    BOOL isDefault = current && [[NSBundle bundleWithURL:current].bundleIdentifier
                                    isEqual:NSBundle.mainBundle.bundleIdentifier];
    NSButton *browser = [NSButton buttonWithTitle:isDefault ? @"Restore Previous App…" : @"Use Spiral…"
                                           target:self
                                           action:@selector(changeDefault:)];
    section(@"General", @"gearshape", @[
        choices(@"Appearance", @"Appearance", @[ @"System", @"Light", @"Dark" ]),
        @[ label(@"New windows open", 13), start ], choices(@"View", @"Default view", viewNames()),
        toggle(@"TabsFollow", @"New tabs open the current folder"), toggle(@"Restore", @"Reopen tabs on launch"),
        toggle(@"Recursive", @"Search subfolders by default"), toggle(@"FoldersFirst", @"Keep folders on top"),
        @[ label(@"Folder app", 13), browser ]
    ]);
    NSSlider *size = [NSSlider sliderWithValue:[prefs() integerForKey:@"IconSize"]
                                      minValue:40
                                      maxValue:160
                                        target:self
                                        action:@selector(preference:)];
    size.identifier = @"IconSize";
    size.continuous = NO;
    [size.widthAnchor constraintEqualToConstant:188].active = YES;
    [size setAccessibilityLabel:@"Icon size"];
    section(@"Files", @"doc.on.doc", @[
        choices(@"Density", @"Row spacing", @[ @"Compact", @"Standard", @"Spacious" ]),
        @[ label(@"Icon size", 13), size ], toggle(@"Thumbnails", @"Show file thumbnails"),
        toggle(@"Stripes", @"Alternate list row colors"), toggle(@"Hidden", @"Show hidden files by default"),
        toggle(@"ShowTags", @"Show tags in sidebar")
    ]);
    section(@"Apps", @"square.grid.2x2", self.appChoiceRows);
    NSMutableArray<NSButton *> *locations = [NSMutableArray new];
    for (auto &location : sidebarLocations()) {
        NSButton *option = toggle(location.key, location.title)[1];
        option.state = showsLocation(location);
        option.toolTip = location.path.stringByExpandingTildeInPath;
        option.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [option.widthAnchor constraintLessThanOrEqualToConstant:185].active = YES;
        [locations addObject:option];
    }
    NSMutableArray *rows = [NSMutableArray new];
    NSUInteger half = (locations.count + 1) / 2;
    for (NSUInteger i = 0; i < half; ++i) {
        NSView *right = i + half < locations.count ? locations[i + half] : NSGridCell.emptyContentView;
        [rows addObject:@[ locations[i], right ]];
    }
    section(@"Sidebar", @"sidebar.left", rows);
    section(@"Transfers", @"arrow.up.arrow.down", @[
        choices(@"DragBehavior", @"Drags in Spiral", @[ @"Move on same disk", @"Always copy", @"Always move" ]),
        toggle(@"VerifyCopies", @"Verify copied data after writing"),
        toggle(@"NetworkThumbnails", @"Preview files on network drives"),
        toggle(@"RememberServers", @"Remember recent server addresses")
    ]);
    section(@"Controls", @"computermouse", @[
        toggle(@"Swipe", @"Swipe to go back and forward"), toggle(@"Pinch", @"Pinch to zoom icons and list rows"),
        toggle(@"ForceClick", @"Force click for Quick Look"),
        toggle(@"MouseNavigation", @"Use mouse side buttons for history"),
        toggle(@"CommanderKeys", @"Use F3, F5–F8 for file actions"),
        @[
            NSGridCell.emptyContentView, [NSButton buttonWithTitle:@"Keyboard Shortcuts…"
                                                            target:self
                                                            action:@selector(showShortcuts:)]
        ]
    ]);
    section(@"Layout", @"rectangle.split.2x1", @[
        toggle(@"AdaptiveColumns", @"Fit list columns in narrow panes"), toggle(@"Sidebar", @"Show sidebar"),
        toggle(@"Inspector", @"Show preview pane"), toggle(@"PathBar", @"Show path bar"),
        toggle(@"StatusBar", @"Show item counts and free space"),
        toggle(@"VerticalSplit", @"Stack dual panes vertically"),
        @[
            NSGridCell.emptyContentView, [NSButton buttonWithTitle:@"Customize Toolbar…"
                                                            target:self
                                                            action:@selector(customize:)]
        ]
    ]);
    if (!self.analyzer) {
        self.analyzer = [SPAnalyzer new];
        self.analyzer.browser = self;
    }
    section(@"Disk Map", @"square.grid.3x3", self.analyzer.settingsRows);
    window.contentViewController = tabs;
    [tabs fit:tabs.tabView.selectedTabViewItem];
    [window center];
    [window makeKeyAndOrderFront:nil];
}
@end
