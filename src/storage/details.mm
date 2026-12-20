#import "storage/analyzer_private.hpp"

@implementation SPAnalyzer (Details)
- (void)getInfo:(id)sender {
    if (![self enabled:@selector(getInfo:)] || self.window.attachedSheet) return;
    const Directory *directory = selection ? selection->folder.get() : folder;
    NSString *path = native(pathOf(*snapshot, selection ? *owner : *folder, selection));
    uint64_t allocated = selection ? snapshot->sizeOf(*selection, Measure::Allocated)
                                   : snapshot->sizeOf(*folder, Measure::Allocated);
    uint64_t logical =
        selection ? snapshot->sizeOf(*selection, Measure::Logical) : snapshot->sizeOf(*folder, Measure::Logical);
    NSMutableArray *rows = [NSMutableArray new];
    auto row = ^(NSString *title, NSString *value) {
        NSTextField *field = label(value, 13);
        field.selectable = YES;
        field.toolTip = value;
        [rows addObject:@[ label(title, 12, YES), field ]];
    };
    if (directory && directory->unread && !directory->descendants) {
        row(@"Status", directory->offline ? @"Cloud only" : @"Unreadable");
    } else {
        if (selection && owner->isOffline(*selection)) row(@"Status", @"Cloud only");
        row(@"Size on disk", exactSize(allocated));
        row(@"Logical size", exactSize(logical));
        if (selection)
            row(@"Share of folder", share(selection->bytes, folder->bytes));
        else if (snapshot->volume.capacity) {
            row(@"Share of volume", share(allocated, snapshot->volume.capacity));
            row(@"Volume available", [NSString stringWithFormat:@"%@ of %@", sizeText(snapshot->volume.available),
                                                                sizeText(snapshot->volume.capacity)]);
        }
        if (directory) {
            row(@"Enclosed items", number(directory->descendants));
            if (directory->cloudOnly) row(@"Cloud only", number(directory->cloudOnly));
            if (directory->skipped) row(@"Unread", number(directory->skipped));
        }
        if (selection && selection->linked)
            row(@"Hard links",
                [NSString stringWithFormat:@"%@ · Counted once", number(owner->linkCount(*selection))]);
        auto date = [](uint32_t t) { return t ? dateText([NSDate dateWithTimeIntervalSince1970:t]) : @"—"; };
        row(directory ? @"Latest file change" : @"Modified",
            date(selection ? selection->modified : folder->lastModified));
        row(directory ? @"Latest file access" : @"Last access",
            date(selection ? selection->accessed : folder->newest));
        if (selection) {
            auto hint = overlayHint(*owner, *selection, Overlay::Cleanup, colorTime, folder);
            if (hint != "No cleanup hint") row(@"Cleanup hint", native(hint));
        }
    }
    NSGridView *grid = [NSGridView gridViewWithViews:rows];
    grid.columnSpacing = 14;
    grid.rowSpacing = 8;
    grid.rowAlignment = NSGridRowAlignmentFirstBaseline;
    [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    [grid columnAtIndex:1].xPlacement = NSGridCellPlacementLeading;
    NSTextField *name = label(selection ? path.lastPathComponent : self.window.title, 16);
    name.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    NSTextField *location = label(path, 12, YES);
    location.selectable = YES;
    location.toolTip = path;
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(done:)];
    done.keyEquivalent = @"\r";
    NSButton *copy = [NSButton buttonWithTitle:@"Copy Path" target:self action:@selector(copyPath:)];
    NSStackView *body =
        stack(@[ stack(@[ name, location ], YES, 3), grid, stack(@[ copy, [NSView new], done ]) ], YES, 18, 20);
    body.edgeInsets = NSEdgeInsetsMake(20, 20, 18, 20);
    NSPanel *sheet =
        [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 430, 300)
                                   styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                                     backing:NSBackingStoreBuffered
                                       defer:NO];
    sheet.title = @"Storage Details";
    sheet.titleVisibility = NSWindowTitleHidden;
    sheet.titlebarAppearsTransparent = YES;
    pin(body, sheet.contentView);
    [sheet setContentSize:NSMakeSize(430, body.fittingSize.height)];
    [self.window beginSheet:sheet completionHandler:nil];
}
- (void)done:(NSButton *)sender {
    [self.window endSheet:sender.window];
}
@end
