#import "browser/artwork.hpp"
#import "browser/utility.hpp"
#import "storage/analyzer.hpp"
#include "usage.hpp"

namespace {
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

@interface SPUsageView : SPUtilityController <NSTableViewDelegate, NSTableViewDataSource> {
    std::shared_ptr<UsageReport> _report;
}
@property(weak) SPAnalyzer *analyzer;
@property SPUtilityList *list;
@property NSSegmentedControl *mode;
@property NSButton *reveal;
@property NSTextField *summary, *message;
@end

@implementation SPUsageView
- (instancetype)initWithAnalyzer:(SPAnalyzer *)analyzer report:(std::shared_ptr<UsageReport>)report {
    if (!(self = [super initWithTitle:@"Disk Usage Changes"
                                 size:NSMakeSize(702, 468)
                              minimum:NSMakeSize(536, 240)]))
        return nil;
    self.analyzer = analyzer;
    _report = report;
    SPFileIcon *icon = [SPFileIcon new];
    icon.inspect = YES;
    [icon showFolder:directoryURL(native(report->root)) size:32];
    [icon.widthAnchor constraintEqualToConstant:32].active = YES;
    [icon.heightAnchor constraintEqualToConstant:32].active = YES;
    NSTextField *location = label(native(report->root).stringByAbbreviatingWithTildeInPath, 13);
    location.toolTip = native(report->root);
    NSString *totals = [NSString stringWithFormat:@"%@ → %@   ·   %@", sizeText(report->before),
                                                  sizeText(report->after), delta(report->before, report->after)];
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
    self.list = [SPUtilityList new];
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
    self.list.openRows = ^{
        [weak showInMap:nil];
    };
    self.list.selectionMenu = ^{
        return [weak menu];
    };
    self.list.copyRows = ^{
        [weak copyPaths:nil];
    };
    self.list.previewRows = ^{
        [weak preview:nil];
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
        NSTextField *warning =
            label(@"Some paths couldn’t be read. Changes may reflect differences in access.", 12);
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
    const auto &item = [self changes].largest[row];
    if ([col.identifier isEqual:@"name"]) {
        NSString *path = native(item.path);
        SPNode *node = [SPNode new];
        node.name = path.lastPathComponent;
        node.folder = self.mode.selectedSegment == 1;
        NSImage *image = item.kind == ChangeKind::Removed ? symbol(@"minus.circle") : typeIcon(node, 22);
        NSImageView *icon = [NSImageView imageViewWithImage:image];
        [icon.widthAnchor constraintEqualToConstant:22].active = YES;
        [icon.heightAnchor constraintEqualToConstant:22].active = YES;
        NSString *directory = path.stringByDeletingLastPathComponent.stringByAbbreviatingWithTildeInPath;
        NSView *name =
            stack(@[ icon, stack(@[ label(node.name, 13), label(directory, 11, YES) ], YES, 1) ], NO, 7);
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
    self.reveal.enabled = item && item->inode;
}
- (SPNode *)currentFile:(const SpaceChange &)change {
    SPAnalyzer *analyzer = self.analyzer;
    if (!analyzer || !analyzer->snapshot || !change.inode) return nil;
    Item item = locate(*analyzer->snapshot, change.path, change.inode);
    return item.entry ? [analyzer fileForOwner:item.owner entry:item.entry] : nil;
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    return fileWriter([self currentFile:[self changes].largest[row]]);
}
- (void)copyPaths:(id)sender {
    NSMutableArray *paths = [NSMutableArray new];
    [self.list.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *) {
        [paths addObject:native([self changes].largest[i].path)];
    }];
    copyText([paths componentsJoinedByString:@"\n"]);
}
- (void)showInMap:(id)sender {
    SPAnalyzer *analyzer = self.analyzer;
    const auto *entry = self.selectedChange;
    if (!entry || !entry->inode) return;
    if (![self currentFile:*entry]) {
        [self showError:[NSError
                            errorWithDomain:@"Spiral"
                                       code:1
                                   userInfo:@{
                                       NSLocalizedDescriptionKey :
                                           @"This item is no longer in the current scan. Rescan and compare again."
                                   }]];
        return;
    }
    Item item = locate(*analyzer->snapshot, entry->path, entry->inode);
    [analyzer.window makeKeyAndOrderFront:nil];
    [analyzer navigate:item.owner];
    [analyzer selectOwner:item.owner entry:item.entry];
    if (item.entry->bytes) [analyzer.map zoomToSelection];
}
- (void)preview:(id)sender {
    const auto *entry = self.selectedChange;
    SPNode *file = entry ? [self currentFile:*entry] : nil;
    if (file) [(SPInspectionPanel *)self.window previewFiles:@[ file ]];
}
- (NSMenu *)menu {
    if (!self.list.numberOfSelectedRows) return nil;
    const auto *entry = self.selectedChange;
    SPNode *file = entry ? [self currentFile:*entry] : nil;
    if (!file) {
        NSMenu *menu = [NSMenu new];
        addAction(menu, @"path", self.list.numberOfSelectedRows > 1 ? @"Copy Paths" : @"Copy Path", @"doc.on.doc",
                  @selector(copyPaths:), self);
        return menu;
    }
    SPFileContext *context = [SPFileContext items:@[ file ]
                                        directory:file.url.URLByDeletingLastPathComponent
                                             pane:spiralApp().current.active];
    context.previewWindow = self.window;
    NSMenu *menu = context.menu;
    NSMenuItem *item =
        addAction(menu, @"showInMap", @"Show in Map", @"square.grid.3x3", @selector(showInMap:), self);
    [menu removeItem:item];
    [menu insertItem:item atIndex:0];
    return menu;
}
@end

void showSpaceChanges(SPAnalyzer *analyzer, std::shared_ptr<UsageReport> report) {
    [[[SPUsageView alloc] initWithAnalyzer:analyzer report:std::move(report)] present];
}
