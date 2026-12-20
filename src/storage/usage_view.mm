#import "storage/review_table.hpp"
#import "storage/analyzer_private.hpp"
#include "usage.hpp"

namespace {
NSView *centeredCell(NSView *content) {
    NSTableCellView *cell = [NSTableCellView new];
    [cell addSubview:content];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor],
        [content.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]
    ]];
    return cell;
}
NSString *delta(uint64_t before, uint64_t after) {
    if (before == after) return @"Unchanged";
    return after > before ? [@"+" stringByAppendingString:sizeText(after - before)]
                          : [@"−" stringByAppendingString:sizeText(before - after)];
}
NSString *changeTitle(const SpaceChange &item) {
    if (item.kind == ChangeKind::Added) return @"New";
    if (item.kind == ChangeKind::Removed) return @"Removed";
    return delta(item.before, item.after);
}
}

@interface SPUsageView : NSWindowController <NSTableViewDelegate, NSTableViewDataSource, NSWindowDelegate> {
    std::shared_ptr<UsageReport> _report;
}
@property(weak) SPAnalyzer *analyzer;
@property SPReviewTable *list;
@property NSSegmentedControl *mode;
@property NSButton *reveal;
@property NSTextField *summary, *message;
@end

@implementation SPUsageView
- (instancetype)initWithAnalyzer:(SPAnalyzer *)analyzer report:(std::shared_ptr<UsageReport>)report {
    SPAnalyzerWindow *panel =
        [[SPAnalyzerWindow alloc] initWithContentRect:NSMakeRect(0, 0, 702, 468)
                                            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                      NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
    if (!(self = [super initWithWindow:panel])) return nil;
    panel.title = @"Disk Usage Changes";
    panel.contentMinSize = NSMakeSize(536, 240);
    panel.tabbingMode = NSWindowTabbingModeDisallowed;
    panel.releasedWhenClosed = NO;
    panel.delegate = self;
    [panel center];
    [panel setFrameAutosaveName:@"Disk Usage Changes"];
    self.analyzer = analyzer;
    _report = report;
    NSImageView *icon = [NSImageView imageViewWithImage:symbol(@"chart.bar")];
    icon.contentTintColor = NSColor.controlAccentColor;
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    [icon.widthAnchor constraintEqualToConstant:32].active = YES;
    [icon.heightAnchor constraintEqualToConstant:32].active = YES;
    NSTextField *location = label(native(report->root).stringByAbbreviatingWithTildeInPath, 13);
    location.toolTip = native(report->root);
    NSString *totals =
        report->partial
            ? [NSString stringWithFormat:@"%@ → %@ measured", sizeText(report->before), sizeText(report->after)]
            : [NSString stringWithFormat:@"%@ → %@   ·   %@", sizeText(report->before), sizeText(report->after),
                                         delta(report->before, report->after)];
    self.mode = [NSSegmentedControl segmentedControlWithLabels:@[ @"Files", @"Folders" ]
                                                  trackingMode:NSSegmentSwitchTrackingSelectOne
                                                        target:self
                                                        action:@selector(update:)];
    self.mode.selectedSegment = report->files.total || !report->folders.total ? 0 : 1;
    [self.mode setAccessibilityLabel:@"Changes by item type"];
    [self.mode setToolTip:@"Largest changes to individual files" forSegment:0];
    [self.mode setToolTip:@"Folder totals include their subfolders. Use the overall totals for the net change."
               forSegment:1];
    NSStackView *header =
        stack(@[ icon, stack(@[ location, label(totals, 12, YES) ], YES, 2), [NSView new], self.mode ], NO, 10);
    self.list = [SPReviewTable new];
    // Resolve against a stable tree. Starting a new scan invalidates the request.
    self.list.verificationQueue = analyzer.scanQueue;
    self.list.rowHeight = 38;
    [self.list setAccessibilityLabel:report->measure == Measure::Logical ? @"Largest changes by logical size"
                                                                         : @"Largest changes by allocated space"];
    [self.list column:@"name" title:@"Name" width:295];
    [self.list column:@"before" title:@"Before" width:108];
    [self.list column:@"after" title:@"Now" width:108];
    [self.list column:@"delta" title:@"Change" width:108];
    self.list.dataSource = self;
    self.list.delegate = self;
    __weak SPUsageView *weak = self;
    self.list.allowsMultipleSelection = YES;
    self.list.showInMap = ^{
        [weak showInMap:nil];
    };
    self.list.pathAt = ^NSString *(NSInteger row) {
        SPUsageView *view = weak;
        return view && size_t(row) < [view changes].largest.size() ? native([view changes].largest[row].path)
                                                                   : nil;
    };
    self.list.canResolveRow = ^BOOL(NSInteger row) {
        SPUsageView *view = weak;
        return view && [view matchesScan] && size_t(row) < [view changes].largest.size() &&
               [view changes].largest[row].inode;
    };
    self.list.verificationAt = ^SPReviewVerification(NSInteger row) {
        SPUsageView *view = weak;
        if (!view || ![view matchesScan] || size_t(row) >= [view changes].largest.size()) return nil;
        return [view verificationFor:[view changes].largest[row]];
    };
    NSView *middle = [NSView new];
    pin(scroller(self.list), middle);
    self.message = label(report->measure == Measure::Logical ? @"No changes in logical size"
                                                             : @"No changes in allocated space",
                         13, YES);
    self.message.translatesAutoresizingMaskIntoConstraints = NO;
    [middle addSubview:self.message];
    [self.message.centerXAnchor constraintEqualToAnchor:middle.centerXAnchor].active = YES;
    [self.message.centerYAnchor constraintEqualToAnchor:middle.centerYAnchor].active = YES;
    self.summary = label(@"", 11, YES);
    self.reveal = [NSButton buttonWithTitle:@"Show in Map" target:self action:@selector(showInMap:)];
    self.reveal.toolTip = @"Select the current item in the disk map.";
    NSStackView *buttons = stack(@[ self.summary, [NSView new], self.reveal ], NO, 10);
    NSMutableArray *parts = [NSMutableArray arrayWithObject:header];
    if (report->partial) {
        NSTextField *warning = label(@"Some paths couldn’t be read. Only verified changes are listed.", 12);
        warning.textColor = NSColor.systemOrangeColor;
        [parts addObject:warning];
    }
    [parts addObjectsFromArray:@[ middle, buttons ]];
    NSStackView *body = stack(parts, YES, 10, 14);
    body.edgeInsets = NSEdgeInsetsMake(12, 14, 14, 14);
    pin(body, self.window.contentView);
    self.window.initialFirstResponder = self.list;
    [self update:nil];
    return self;
}
- (const SpaceChanges &)changes {
    return self.mode.selectedSegment ? _report->folders : _report->files;
}
- (const SpaceChange *)selectedChange {
    auto &changes = [self changes].largest;
    NSInteger row = self.list.selectedRow;
    return self.list.numberOfSelectedRows == 1 && (size_t)row < changes.size() ? &changes[row] : nullptr;
}
- (void)update:(id)sender {
    auto &changes = [self changes];
    [self.list deselectAll:nil];
    [self.list reloadData];
    if (!changes.largest.empty()) [self.list scrollRowToVisible:0];
    self.message.hidden = !changes.largest.empty();
    self.reveal.enabled = NO;
    NSString *amount = changes.total > changes.largest.size()
                           ? [NSString stringWithFormat:@"Largest %@ of %@", number(changes.largest.size()),
                                                        number(changes.total)]
                           : number(changes.total);
    self.summary.stringValue =
        [NSString stringWithFormat:@"%@ %@  ·  %@", amount, changes.total == 1 ? @"change" : @"changes",
                                   self.mode.selectedSegment              ? @"Folder totals overlap"
                                   : _report->measure == Measure::Logical ? @"Logical size per path"
                                                                          : @"Allocated space per path"];
    self.summary.toolTip =
        @"A rename can appear as one removed path and one new path. Shared hard links count once per scan.";
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return [self changes].largest.size();
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)col row:(NSInteger)row {
    const auto &rows = [self changes].largest;
    if (size_t(row) >= rows.size()) return nil;
    const auto &item = rows[row];
    if ([col.identifier isEqual:@"name"]) {
        NSString *path = native(item.path);
        NSImage *image = item.kind == ChangeKind::Removed
                             ? symbol(@"minus.circle")
                             : symbol(self.mode.selectedSegment ? @"folder.fill" : @"doc.fill");
        NSImageView *icon = [NSImageView imageViewWithImage:image];
        [icon.widthAnchor constraintEqualToConstant:22].active = YES;
        [icon.heightAnchor constraintEqualToConstant:22].active = YES;
        NSString *directory = path.stringByDeletingLastPathComponent.stringByAbbreviatingWithTildeInPath;
        NSView *name = stack(
            @[ icon, stack(@[ label(path.lastPathComponent, 13), label(directory, 11, YES) ], YES, 1) ], NO, 7);
        name.toolTip = path;
        return centeredCell(name);
    }
    BOOL change = [col.identifier isEqual:@"delta"], prior = [col.identifier isEqual:@"before"];
    BOOL absent = (prior && item.kind == ChangeKind::Added) || (!prior && item.kind == ChangeKind::Removed);
    NSString *text = change ? changeTitle(item) : absent ? @"—" : sizeText(prior ? item.before : item.after);
    NSTextField *field = label(text, 12, !change);
    field.font = [NSFont monospacedDigitSystemFontOfSize:12
                                                  weight:change ? NSFontWeightMedium : NSFontWeightRegular];
    if (change) field.textColor = item.after > item.before ? NSColor.systemOrangeColor : NSColor.systemBlueColor;
    field.toolTip = [NSString stringWithFormat:@"%@ → %@ bytes", number(item.before), number(item.after)];
    return centeredCell(field);
}
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    const auto *item = self.selectedChange;
    self.reveal.enabled = item && item->inode && [self matchesScan];
}
- (BOOL)matchesScan {
    SPAnalyzer *analyzer = self.analyzer;
    const auto *scan = analyzer ? analyzer->snapshot.get() : nullptr;
    return scan && !analyzer.detached && !analyzer.moving && scan->path == _report->scanRoot &&
           scan->device == _report->device && scan->root.inode == _report->rootInode;
}
- (SPReviewVerification)verificationFor:(const SpaceChange &)change {
    SPAnalyzer *analyzer = self.analyzer;
    if (![self matchesScan] || !change.inode) return nil;
    auto held = analyzer->snapshot;
    auto path = change.path;
    auto inode = change.inode;
    return ^NSURL *(Item &item) {
        item = locate(*held, path, inode);
        if (!item.entry || !ViewState(*held, *item.owner, item).matchesSelection()) return nil;
        return [NSURL fileURLWithPath:native(path) isDirectory:!!item.entry->folder];
    };
}
- (void)showInMap:(id)sender {
    if (!self.selectedChange || !self.selectedChange->inode) return;
    __weak SPUsageView *weak = self;
    [self.list resolveSelection:^(NSURL *url, Item item) {
        SPUsageView *view = weak;
        SPAnalyzer *analyzer = view.analyzer;
        if (!view || !analyzer) return;
        if (!url || !item.entry || ![view matchesScan] || analyzer.window.attachedSheet) {
            NSAlert *alert = [NSAlert new];
            alert.messageText = analyzer.window.attachedSheet
                                    ? @"Finish the current action first."
                                    : @"This item is no longer in the current scan. Rescan and compare again.";
            [alert beginSheetModalForWindow:view.window completionHandler:nil];
            return;
        }
        [analyzer.window makeKeyAndOrderFront:nil];
        [analyzer navigate:item.owner];
        [analyzer selectOwner:item.owner entry:item.entry];
        if (item.entry->bytes) [analyzer.map zoomToSelection];
    }];
}
- (void)windowWillClose:(NSNotification *)note {
    [self.list closePreview];
    if (self.analyzer.comparison == self) self.analyzer.comparison = nil;
}
@end

void showSpaceChanges(SPAnalyzer *analyzer, std::shared_ptr<UsageReport> report) {
    [analyzer.comparison close];
    analyzer.comparison = [[SPUsageView alloc] initWithAnalyzer:analyzer report:std::move(report)];
    [analyzer.comparison showWindow:nil];
}
