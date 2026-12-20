#import "storage/analyzer_private.hpp"

@implementation SPAnalyzer (Settings)
- (void)applyAppearance {
    NSInteger choice = [prefs() integerForKey:@"Appearance"];
    NSApp.appearance = choice == 1   ? [NSAppearance appearanceNamed:NSAppearanceNameAqua]
                       : choice == 2 ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]
                                     : nil;
}
- (void)openLog:(id)sender {
    [self record:@"open-log" detail:@""];
    dispatch_async(_logQueue, ^{
        NSURL *url = [NSURL fileURLWithPath:native(logPath())];
        BOOL exists = [files() fileExistsAtPath:url.path];
        dispatch_async(dispatch_get_main_queue(), ^{
            if ((!exists || ![desktop() openURL:url]) && self.preferences.visible) {
                NSAlert *alert = [NSAlert new];
                alert.messageText = @"No activity log is available yet.";
                [alert beginSheetModalForWindow:self.preferences completionHandler:nil];
            }
        });
    });
}
- (void)preferenceChanged:(NSControl *)sender {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([sender.identifier isEqual:@"Workers"]) {
        _settings.workers = ((NSPopUpButton *)sender).selectedItem.tag;
        [defaults setInteger:_settings.workers forKey:@"Workers"];
    } else if ([sender.identifier isEqual:@"Overlay"]) {
        _settings.overlay = static_cast<Overlay>(((NSPopUpButton *)sender).indexOfSelectedItem);
        [defaults setInteger:int(_settings.overlay) forKey:@"Overlay"];
        [self applyPalette:_settings.overlay];
    } else if ([sender isKindOfClass:NSPopUpButton.class]) {
        [defaults setInteger:((NSPopUpButton *)sender).indexOfSelectedItem forKey:sender.identifier];
        if ([sender.identifier isEqual:@"Appearance"])
            [self applyAppearance];
        else
            [self.map applyControls];
    } else {
        bool enable = ((NSButton *)sender).state == NSControlStateValueOn;
        _logging = _settings.logging = enable;
        [defaults setBool:enable forKey:@"Logging"];
    }
    [self record:@"settings"
          detail:[NSString stringWithFormat:@"workers=%u overlay=%@ logging=%d", _settings.workers,
                                            @(palette(_settings.overlay).title), _settings.logging]];
}
- (NSArray *)settingsRows {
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
    workers.identifier = @"Workers";
    overlays.identifier = @"Overlay";
    NSPopUpButton *tips = [NSPopUpButton new], *speed = [NSPopUpButton new];
    tips.identifier = @"MapTips";
    speed.identifier = @"WheelSpeed";
    [tips addItemsWithTitles:@[ @"Off", @"Brief", @"Standard", @"Extended" ]];
    [speed addItemsWithTitles:@[ @"Slow", @"Standard", @"Fast" ]];
    NSPopUpButton *appearance = [NSPopUpButton new];
    appearance.identifier = @"Appearance";
    [appearance addItemsWithTitles:@[ @"System", @"Light", @"Dark" ]];
    for (NSPopUpButton *control in @[ tips, speed, appearance ]) {
        NSInteger value = [prefs() integerForKey:control.identifier];
        [control selectItemAtIndex:std::clamp<NSInteger>(value, 0, control.numberOfItems - 1)];
    }
    tips.toolTip = @"How long to show details when you pause over the map. The status bar always updates.";
    speed.toolTip = @"Adjust zoom with the scroll wheel or ⌘-scroll. Pinch and pan follow your fingers.";
    for (NSControl *c in @[ workers, overlays, tips, speed, appearance ]) {
        c.target = self;
        c.action = @selector(preferenceChanged:);
    }
    NSButton *logs = [NSButton checkboxWithTitle:@"Record activity"
                                          target:self
                                          action:@selector(preferenceChanged:)];
    logs.state = _settings.logging ? NSControlStateValueOn : NSControlStateValueOff;
    logs.toolTip = @"Record local activity and timings without file names or paths. Logs rotate at 1 MB.";
    NSButton *open = [NSButton buttonWithTitle:@"Open Activity Log" target:self action:@selector(openLog:)];
    return @[
        @[ label(@"Appearance", 13), appearance ], @[ [NSTextField labelWithString:@"Scan workers"], workers ],
        @[ [NSTextField labelWithString:@"Default palette"], overlays ],
        @[ [NSTextField labelWithString:@"Map tooltips"], tips ],
        @[ [NSTextField labelWithString:@"Scroll wheel zoom"], speed ],
        @[ [NSTextField labelWithString:@"Logging"], logs ], @[ [NSGridCell emptyContentView], open ]
    ];
}
- (void)settings:(id)sender {
    if (!self.preferences) {
        NSGridView *grid = [NSGridView gridViewWithViews:[self settingsRows]];
        grid.rowSpacing = 10;
        grid.columnSpacing = 12;
        grid.yPlacement = NSGridCellPlacementCenter;
        [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
        [grid columnAtIndex:1].xPlacement = NSGridCellPlacementLeading;
        NSSize size = grid.fittingSize;
        self.preferences =
            [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, MAX(392, size.width + 64), size.height + 48)
                                        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                          backing:NSBackingStoreBuffered
                                            defer:NO];
        self.preferences.title = @"Spiral Settings";
        self.preferences.releasedWhenClosed = NO;
        NSView *content = self.preferences.contentView;
        [content addSubview:grid];
        grid.translatesAutoresizingMaskIntoConstraints = NO;
        [grid.centerXAnchor constraintEqualToAnchor:content.centerXAnchor].active = YES;
        [grid.centerYAnchor constraintEqualToAnchor:content.centerYAnchor].active = YES;
        [self.preferences center];
    }
    [self.preferences makeKeyAndOrderFront:nil];
}
@end
