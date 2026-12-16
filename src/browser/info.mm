#import "browser/info.hpp"
#import "browser/file_views.hpp"

@implementation SPInfoPanel
- (void)cancelOperation:(id)sender {
    [self performClose:sender];
}
@end

@interface SPInfoFields : NSStackView
@end
@implementation SPInfoFields
- (BOOL)isFlipped {
    return YES;
}
@end

namespace {
constexpr CGFloat width = 400;
constexpr CGFloat margin = 16;
constexpr CGFloat fieldWidth = width - 2 * margin;

BOOL readOnlyContext(NSWindow *window) {
    return window.isSheet ||
           ([window isKindOfClass:SPInspectionPanel.class] && !((SPInspectionPanel *)window).allowsFileChanges);
}

NSBox *separator() {
    NSBox *line = [NSBox new];
    line.boxType = NSBoxSeparator;
    return line;
}
}

@implementation SPItemInfo
- (void)windowWillClose:(NSNotification *)notification {
    ++self.generation;
    [self.measurement cancel];
    [self.preview display:nil pane:nil];
    [spiralApp().information removeObject:self];
}
- (void)scan:(id)sender {
    [spiralApp() scan:self.urls.firstObject];
}
- (void)previewItems:(id)sender {
    [(SPInfoPanel *)self.window previewFiles:self.items];
}
- (void)showInFinder:(id)sender {
    [desktop() activateFileViewerSelectingURLs:self.urls];
}
- (void)copyLocation:(NSButton *)button {
    NSPasteboard *board = spiralApp().fileBoard;
    [board clearContents];
    [board setString:[[self.urls valueForKey:@"path"] componentsJoinedByString:@"\n"]
             forType:NSPasteboardTypeString];
}
- (void)fit {
    NSWindow *window = self.window;
    CGFloat needed = ceil(self.fields.fittingSize.height);
    self.fields.frame = NSMakeRect(0, 0, fieldWidth, needed);
    NSScreen *screen = window.screen ?: NSScreen.mainScreen;
    NSRect available = screen.visibleFrame;
    CGFloat limit = MAX(150, NSHeight(available) - 194);
    self.height.constant = MIN(needed, limit);
    CGFloat contentHeight = ceil(window.contentView.fittingSize.height);
    NSRect frame = [window frameRectForContentRect:NSMakeRect(0, 0, width, contentHeight)];
    frame.origin = NSMakePoint(NSMinX(window.frame), NSMaxY(window.frame) - NSHeight(frame));
    if (screen && window.visible && NSIntersectsRect(window.frame, available)) {
        frame.origin.y = MAX(NSMinY(available) + 8, frame.origin.y);
        frame = [window constrainFrameRect:frame toScreen:screen];
    }
    [window setFrame:frame display:YES];
}
- (void)addRow:(NSView *)row {
    [self.fields addArrangedSubview:row];
    [row.widthAnchor constraintEqualToAnchor:self.fields.widthAnchor].active = YES;
}
- (void)addControl:(NSView *)control label:(NSString *)name {
    NSTextField *key = label(name, 12, YES);
    key.alignment = NSTextAlignmentRight;
    [key.widthAnchor constraintEqualToConstant:96].active = YES;
    [self addRow:stack(@[ key, control ], NO, 10)];
}
- (NSTextField *)field:(NSString *)name value:(NSString *)text {
    NSTextField *value = label(text.length ? text : @"—", 12);
    value.toolTip = text;
    value.selectable = YES;
    [value setAccessibilityLabel:name];
    [self addControl:value label:name];
    return value;
}
- (BOOL)section:(NSString *)title {
    if (self.fields.arrangedSubviews.count) [self addRow:separator()];
    BOOL expanded = [self.expanded containsObject:title];
    NSButton *header = [NSButton buttonWithTitle:[@" " stringByAppendingString:title]
                                           image:symbol(expanded ? @"chevron.down" : @"chevron.right")
                                          target:self
                                          action:@selector(toggle:)];
    header.identifier = title;
    header.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    header.bordered = NO;
    header.alignment = NSTextAlignmentLeft;
    header.imagePosition = NSImageLeading;
    header.contentTintColor = NSColor.secondaryLabelColor;
    header.image = [header.image
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:10
                                                                                     weight:NSFontWeightBold]];
    header.toolTip = [NSString stringWithFormat:@"%@ %@", expanded ? @"Collapse" : @"Expand", title];
    [header setAccessibilityLabel:header.toolTip];
    [header.heightAnchor constraintEqualToConstant:20].active = YES;
    [self addRow:header];
    return expanded;
}
- (void)toggle:(NSButton *)sender {
    NSString *title = sender.identifier;
    if ([self.expanded containsObject:title])
        [self.expanded removeObject:title];
    else
        [self.expanded addObject:title];
    [self populate];
}
- (void)showProblem:(NSString *)message {
    NSAlert *alert = [NSAlert new];
    alert.messageText = message;
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)reload {
    ++self.generation;
    [self.measurement cancel];
    self.measurement = nil;
    self.measured = NO;
    self.details = nil;
    BOOL multiple = self.urls.count > 1;
    self.name.stringValue = self.name.toolTip =
        multiple ? [number(self.urls.count) stringByAppendingString:@" Items"] : titleFor(self.urls.firstObject);
    self.window.title =
        multiple ? @"Multiple Item Info" : [self.name.stringValue stringByAppendingString:@" Info"];
    self.icon.toolTip = multiple ? @"Drag the selected items" : self.urls.firstObject.path;
    [self.icon setAccessibilityLabel:multiple ? @"Selected items" : self.name.stringValue];
    self.icon.files = self.items;
    if (multiple) {
        [self populate];
        return;
    }
    NSURL *url = self.urls.firstObject;
    NSUInteger request = self.generation;
    NSString *identity = self.items.firstObject.identity;
    __weak SPItemInfo *weak = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSError *error = nil;
            SPDetails *details = [SPDetails read:url expected:identity error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                SPItemInfo *info = weak;
                if (info.generation != request) return;
                info.quickLook.enabled = info.reveal.enabled = !!details;
                if (!details) {
                    info.icon.files = @[];
                    info.analyze.hidden = YES;
                    info.subtitle.stringValue = @"Information unavailable";
                    for (NSView *row in info.fields.arrangedSubviews) [row removeFromSuperview];
                    NSTextField *problem = [NSTextField
                        wrappingLabelWithString:error.localizedDescription
                                                    ?: @"The item changed. Refresh the folder and try again."];
                    [info addRow:problem];
                    [info field:@"Path" value:url.path];
                    [info fit];
                    return;
                }
                info.details = details;
                info.items = @[ details.item ];
                info.icon.files = info.items;
                info.icon.image = typeIcon(details.item, 48);
                info.subtitle.stringValue = details.item.kind;
                info.analyze.hidden = !(details.item.folder || details.item.package);
                [info populate];
            });
        }
    });
}
- (void)present:(NSArray<SPNode *> *)items directory:(NSURL *)directory parent:(NSWindow *)parent {
    self.restricted = readOnlyContext(parent);
    self.items = items;
    self.urls = items.count ? [items valueForKey:@"url"] : @[ directory ];
    BOOL multiple = items.count > 1;
    self.expanded = [NSMutableSet setWithObject:@"General"];
    self.window = [[SPInfoPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, width, 174)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.window.delegate = self;
    __weak SPItemInfo *weak = self;
    ((SPInfoPanel *)self.window).contextProvider = ^SPFileContext * {
        SPItemInfo *info = weak;
        if (!info.icon.files.count) return nil;
        SPFileContext *context = [SPFileContext items:info.icon.files
                                            directory:info.urls.firstObject.URLByDeletingLastPathComponent
                                                 pane:nil];
        context.inspectionWindow = info.window;
        return context;
    };
    self.window.releasedWhenClosed = NO;
    ((SPInfoPanel *)self.window).hidesOnDeactivate = NO;
    self.window.tabbingMode = NSWindowTabbingModeDisallowed;
    self.window.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    self.window.title =
        multiple ? @"Multiple Item Info" : [titleFor(self.urls.firstObject) stringByAppendingString:@" Info"];
    self.window.titlebarAppearsTransparent = YES;
    self.window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    self.icon = [SPFileIcon new];
    self.icon.image = multiple      ? symbol(@"doc.on.doc")
                      : items.count ? typeIcon(items.firstObject, 48)
                                    : symbol(@"folder");
    self.icon.inspect = YES;
    self.icon.files = items;
    self.icon.toolTip = multiple ? @"Drag the selected items" : self.urls.firstObject.path;
    [self.icon setAccessibilityLabel:multiple ? @"Selected items" : titleFor(self.urls.firstObject)];
    self.icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [self.icon.widthAnchor constraintEqualToConstant:48].active = YES;
    [self.icon.heightAnchor constraintEqualToConstant:48].active = YES;
    self.name = label(
        multiple ? [number(items.count) stringByAppendingString:@" Items"] : titleFor(self.urls.firstObject), 16);
    self.name.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    self.name.selectable = YES;
    self.name.toolTip = self.name.stringValue;
    self.subtitle = label(@"Reading information…", 12, YES);
    NSStackView *header = stack(@[ self.icon, stack(@[ self.name, self.subtitle ], YES, 3) ], NO, 12);
    self.fields = [SPInfoFields new];
    self.fields.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.fields.alignment = NSLayoutAttributeLeading;
    self.fields.spacing = 7;
    [self.fields.widthAnchor constraintEqualToConstant:fieldWidth].active = YES;
    self.scroll = [NSScrollView new];
    self.scroll.hasVerticalScroller = YES;
    self.scroll.autohidesScrollers = YES;
    self.scroll.drawsBackground = NO;
    self.scroll.scrollerStyle = NSScrollerStyleOverlay;
    self.scroll.documentView = self.fields;
    self.height = [self.scroll.heightAnchor constraintEqualToConstant:0];
    self.height.active = YES;
    NSButton *copy = [NSButton buttonWithTitle:multiple ? @"Copy Paths" : @"Copy Path"
                                        target:self
                                        action:@selector(copyLocation:)];
    self.quickLook = iconButton(@"eye", @"Quick Look", self, @selector(previewItems:));
    self.quickLook.enabled = multiple;
    self.reveal = iconButton(@"finder", @"Show in Finder", self, @selector(showInFinder:));
    self.reveal.enabled = multiple;
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self.window action:@selector(performClose:)];
    done.keyEquivalent = @"\r";
    self.analyze = [NSButton buttonWithTitle:@"Analyze" target:self action:@selector(scan:)];
    self.analyze.hidden = YES;
    NSStackView *footer = stack(@[ copy, self.quickLook, self.reveal, [NSView new], self.analyze, done ], NO, 8);
    NSStackView *body = stack(@[ header, separator(), self.scroll, separator(), footer ], YES, 9, margin);
    body.edgeInsets = NSEdgeInsetsMake(8, margin, 12, margin);
    pin(body, self.window.contentView);
    [self fit];
    NSScreen *screen = parent.screen ?: NSScreen.mainScreen;
    NSRect area = screen.visibleFrame;
    CGFloat x = round(NSMidX(area) - width / 2);
    CGFloat y = round(NSMaxY(area) - MIN(90, NSHeight(area) / 8));
    for (NSUInteger i = 0; i < spiralApp().information.count; ++i) {
        BOOL occupied = NO;
        for (NSWindowController *other in spiralApp().information) {
            if (other == self || !other.window.visible) continue;
            NSRect frame = other.window.frame;
            if (fabs(NSMinX(frame) - x) < 20 && fabs(NSMaxY(frame) - y) < 20) occupied = YES;
        }
        if (!occupied) break;
        x += 24;
        y -= 24;
        if (x + width > NSMaxX(area) - 8) x = NSMinX(area) + 24;
        if (y < NSMidY(area)) y = NSMaxY(area) - 32;
    }
    [self.window setFrameTopLeftPoint:NSMakePoint(x, y)];
    [self showWindow:nil];
    [self reload];
}
@end

@implementation SPApplication (Information)
- (void)showInfo:(NSArray<SPNode *> *)items directory:(NSURL *)directory inWindow:(NSWindow *)window {
    if (!self.information) self.information = [NSMutableSet new];
    NSArray *urls = items.count ? [items valueForKey:@"url"] : @[ directory ];
    for (SPItemInfo *info in self.information) {
        if (![info.urls isEqual:urls] || info.restricted != readOnlyContext(window)) continue;
        info.items = items;
        [info reload];
        [info showWindow:nil];
        return;
    }
    SPItemInfo *info = [SPItemInfo new];
    [self.information addObject:info];
    [info present:items directory:directory parent:window];
}
- (void)refreshInformation:(NSArray<SPChange *> *)changes {
    if (!self.information.count) return;
    NSMutableDictionary<NSString *, SPChange *> *affected = [NSMutableDictionary new];
    NSMutableSet<NSString *> *parents = [NSMutableSet new];
    for (SPChange *change in changes) {
        if (change.destination) affected[change.destination.path] = change;
        if (change.action == SPTrash || change.action == SPTags || change.action == SPAttribute ||
            (change.action == SPMove && !change.copiedInsteadOfMoved))
            affected[change.source.path] = change;
    }
    if (!affected.count) return;
    for (NSString *path in affected) {
        NSString *parent = path;
        while (parent.length > 1) {
            parent = parent.stringByDeletingLastPathComponent;
            if ([parents containsObject:parent]) break;
            [parents addObject:parent];
        }
    }
    for (SPItemInfo *info in self.information.copy) {
        NSMutableArray *nodes = [NSMutableArray new];
        BOOL refresh = NO;
        for (SPNode *node in info.items) {
            NSString *path = node.url.path;
            SPChange *change = affected[path];
            if (change || ((node.folder || node.package) && [parents containsObject:path])) refresh = YES;
            if (change && [change.identity isEqual:node.identity] && [change.source.path isEqual:path]) {
                if (change.action == SPTrash && info.items.count > 1) continue;
                if (change.action != SPTrash && change.output) {
                    [nodes addObject:change.output];
                    continue;
                }
            }
            [nodes addObject:node];
        }
        if (!refresh) continue;
        if (!nodes.count) {
            [info close];
            continue;
        }
        info.items = nodes;
        info.urls = [nodes valueForKey:@"url"];
        [info reload];
    }
}
@end
