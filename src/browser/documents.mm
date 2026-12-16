#import "browser/artwork.hpp"
#import "browser/forms.hpp"
#import "browser/utility.hpp"
#import "files/document.hpp"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static SPChange *exportChange(NSArray<SPNode *> *inputs, NSURL *url, NSString *format) {
    SPChange *change = [SPChange action:SPExport node:inputs.firstObject to:url];
    change.document = [SPDocument new];
    change.document.inputs = inputs;
    change.document.format = format;
    return change;
}

@interface SPImageForm : SPForm
@property NSPopUpButton *format, *size;
@property NSSlider *quality;
@property NSTextField *percent;
@end

@implementation SPImageForm
- (void)update:(id)sender {
    BOOL lossy = [@[ @"jpg", @"heic" ] containsObject:self.format.selectedItem.representedObject];
    self.quality.enabled = lossy;
    self.percent.stringValue =
        lossy ? [NSString stringWithFormat:@"%ld%%", (long)self.quality.integerValue] : @"Lossless";
}
- (void)present:(SPWorkspace *)host items:(NSArray<SPNode *> *)items {
    self.format = [NSPopUpButton new];
    for (NSString *key in imageFormats()) {
        [self.format addItemWithTitle:[key isEqual:@"jpg"] ? @"JPEG" : key.uppercaseString];
        self.format.lastItem.representedObject = key;
    }
    self.format.target = self;
    self.format.action = @selector(update:);
    self.size = [NSPopUpButton new];
    for (NSNumber *value in @[ @0, @512, @1024, @1600, @2048, @4096 ]) {
        [self.size addItemWithTitle:value.integerValue
                                        ? [NSString stringWithFormat:@"Up to %@ px", number(value.integerValue)]
                                        : @"Actual Size"];
        self.size.lastItem.tag = value.integerValue;
    }
    self.size.toolTip =
        @"Scale down the longest side and keep the aspect ratio. Smaller images stay at their original size.";
    self.quality = [NSSlider sliderWithValue:85 minValue:1 maxValue:100 target:self action:@selector(update:)];
    self.percent = label(@"", 12, YES);
    self.percent.alignment = NSTextAlignmentRight;
    self.percent.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    [self.percent.widthAnchor constraintEqualToConstant:60].active = YES;
    [self.format setAccessibilityLabel:@"Image format"];
    [self.size setAccessibilityLabel:@"Longest side in pixels"];
    [self.quality setAccessibilityLabel:@"Image quality"];
    [self update:nil];
    NSPopUpButton *destination = [NSPopUpButton new];
    [destination addItemsWithTitles:@[ @"Beside Originals", @"Choose Folder…" ]];
    [destination setAccessibilityLabel:@"Destination"];
    if (!SPSelectionTraits(items).writable) {
        [destination selectItemAtIndex:1];
        destination.enabled = NO;
    }
    NSGridView *grid = [NSGridView gridViewWithViews:@[
        @[ label(@"Format"), self.format ], @[ label(@"Image size"), self.size ],
        @[ label(@"Quality"), stack(@[ self.quality, self.percent ], NO, 6) ],
        @[ label(@"Save copies"), destination ]
    ]];
    grid.rowSpacing = 7;
    grid.columnSpacing = 10;
    grid.yPlacement = NSGridCellPlacementCenter;
    [grid columnAtIndex:0].width = 96;
    [grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    [grid columnAtIndex:1].xPlacement = NSGridCellPlacementFill;
    NSString *title = items.count == 1 ? @"Convert Image"
                                       : [NSString stringWithFormat:@"Convert %@ Images", number(items.count)];
    self.format.toolTip = @"First frame only. Camera and location metadata are omitted.";
    [self showIn:host.window
           title:title
          detail:nil
        controls:@[ grid ]
          action:@"Convert"
          accept:^{
              NSString *format = self.format.selectedItem.representedObject;
              NSUInteger limit = self.size.selectedItem.tag;
              double quality = self.quality.doubleValue / 100;
              auto convert = ^(NSURL *folder) {
                  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                      NSMutableDictionary *reserved = [NSMutableDictionary new];
                      NSMutableArray *changes = [NSMutableArray new];
                      for (SPNode *item in items) {
                          NSURL *directory = folder ?: item.url.URLByDeletingLastPathComponent;
                          if (!reserved[directory.path]) reserved[directory.path] = [NSMutableSet new];
                          NSString *name = nextName(
                              directory,
                              [item.name.stringByDeletingPathExtension stringByAppendingPathExtension:format],
                              reserved[directory.path]);
                          if (!name) break;
                          SPChange *change = exportChange(@[ item ], childURL(directory, name), format);
                          change.document.longestSide = limit;
                          change.document.quality = quality;
                          [changes addObject:change];
                      }
                      dispatch_async(dispatch_get_main_queue(), ^{
                          if (changes.count != items.count)
                              [host alert:@"Couldn’t choose a unique file name"
                                   detail:@"Try saving in another folder."];
                          else
                              [spiralApp() submit:changes title:title];
                      });
                  });
              };
              if (destination.indexOfSelectedItem)
                  chooseDestination(host.window, host.active.url, @"Convert", convert);
              else
                  convert(nil);
          }];
    [self makeFirstResponder:self.format];
}
@end

@interface SPPDFOrder : SPUtilityController <NSTableViewDelegate, NSTableViewDataSource>
@property NSMutableArray<SPNode *> *files;
@property SPUtilityList *list;
@property NSButton *up, *down, *removeButton, *createButton;
@property NSTextField *summary;
@end

@implementation SPPDFOrder
- (instancetype)initWithItems:(NSArray<SPNode *> *)items {
    CGFloat height = std::clamp<CGFloat>(196 + items.count * 34, 262, 502);
    if (!(self = [super initWithTitle:@"Create PDF" size:NSMakeSize(496, height) minimum:NSMakeSize(416, 262)]))
        return nil;
    self.files = items.mutableCopy;
    self.list = [SPUtilityList new];
    self.list.allowsMultipleSelection = NO;
    self.list.headerView = nil;
    self.list.rowHeight = 32;
    [self.list setAccessibilityLabel:@"Documents in page order"];
    [self.list column:@"name" title:@"Page Order" width:350];
    [self.list column:@"type" title:@"Type" width:72];
    self.list.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    [self.list registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    [self.list setDraggingSourceOperationMask:NSDragOperationMove | NSDragOperationCopy forLocal:YES];
    self.list.delegate = self;
    self.list.dataSource = self;
    __weak SPPDFOrder *weak = self;
    self.list.selectionMenu = ^NSMenu * {
        return weak.menu;
    };
    self.list.copyRows = ^{
        [weak.context invokeKey:@"copy"];
    };
    self.list.previewRows = self.list.openRows = ^{
        [weak.context invokeKey:@"quick"];
    };
    self.list.keyHandler = ^BOOL(NSEvent *event) {
        if (event.keyCode != 51 || event.modifierFlags & NSEventModifierFlagCommand) return NO;
        [weak remove:nil];
        return YES;
    };
    ((SPInspectionPanel *)self.window).contextProvider = ^SPFileContext * {
        return weak.context;
    };
    NSScrollView *scroll = [NSScrollView new];
    scroll.documentView = self.list;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.borderType = NSBezelBorder;
    self.up = iconButton(@"chevron.up", @"Move up", self, @selector(move:));
    self.down = iconButton(@"chevron.down", @"Move down", self, @selector(move:));
    self.removeButton = iconButton(@"minus", @"Remove from this PDF", self, @selector(remove:));
    self.summary = label(@"", 12, YES);
    self.createButton = [NSButton buttonWithTitle:@"Create PDF…" target:self action:@selector(save:)];
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(close)];
    cancel.keyEquivalent = @"\e";
    NSButton *add = iconButton(@"plus", @"Add images or PDFs", self, @selector(add:));
    NSStackView *buttons = stack(
        @[ add, self.removeButton, self.up, self.down, self.summary, [NSView new], cancel, self.createButton ], NO,
        8);
    self.createButton.toolTip =
        @"Visible PDF content and the first frame of each image. Form fields and annotations are omitted.";
    NSStackView *body = stack(@[ scroll, buttons ], YES, 12, 16);
    body.edgeInsets = NSEdgeInsetsMake(12, 16, 14, 16);
    pin(body, self.window.contentView);
    [self reload:0];
    self.window.initialFirstResponder = self.list;
    return self;
}
- (SPFileContext *)context {
    NSInteger row = self.list.selectedRow;
    if (row < 0 || row >= (NSInteger)self.files.count) return nil;
    SPNode *item = self.files[row];
    SPFileContext *context = [SPFileContext items:@[ item ]
                                        directory:item.url.URLByDeletingLastPathComponent
                                             pane:nil];
    context.inspectionWindow = self.window;
    return context;
}
- (NSMenu *)menu {
    NSMenu *menu = self.context.menu ?: [NSMenu new];
    if (self.context) {
        [menu addItem:NSMenuItem.separatorItem];
        addAction(menu, @"remove", @"Remove from PDF", @"minus.circle", @selector(remove:), self);
    }
    addAction(menu, @"add", @"Add Files…", @"plus", @selector(add:), self);
    return menu;
}
- (void)reload:(NSInteger)row {
    [self.list reloadData];
    if (self.files.count) {
        row = std::clamp<NSInteger>(row, 0, self.files.count - 1);
        [self.list selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
        [self.list scrollRowToVisible:row];
    }
    self.summary.stringValue =
        [NSString stringWithFormat:@"%@ %@", number(self.files.count), self.files.count == 1 ? @"file" : @"files"];
    self.createButton.enabled = self.files.count > 0;
    [self updateButtons];
}
- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    [self updateButtons];
}
- (void)updateButtons {
    NSInteger row = self.list.selectedRow;
    self.up.enabled = row > 0;
    self.down.enabled = row >= 0 && row + 1 < (NSInteger)self.files.count;
    self.removeButton.enabled = row >= 0;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.files.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPNode *item = self.files[row];
    if ([column.identifier isEqual:@"type"])
        return centeredCell(label(item.name.pathExtension.uppercaseString, 11, YES));
    NSTextField *order = label(number(row + 1), 11, YES);
    order.alignment = NSTextAlignmentRight;
    [order.widthAnchor constraintEqualToConstant:32].active = YES;
    NSImageView *icon = [NSImageView imageViewWithImage:typeIcon(item, 22)];
    [icon.widthAnchor constraintEqualToConstant:22].active = YES;
    [icon.heightAnchor constraintEqualToConstant:22].active = YES;
    NSStackView *name = stack(@[ order, icon, label(item.name, 13) ], NO, 8);
    name.toolTip = item.url.path;
    return centeredCell(name);
}
- (void)moveRow:(NSInteger)from to:(NSInteger)to {
    if (from < 0 || to < 0 || from >= (NSInteger)self.files.count || to >= (NSInteger)self.files.count ||
        from == to)
        return;
    SPNode *node = self.files[from];
    [self.files removeObjectAtIndex:from];
    [self.files insertObject:node atIndex:to];
    [self reload:to];
}
- (void)move:(id)sender {
    NSInteger row = self.list.selectedRow;
    [self moveRow:row to:row + (sender == self.up ? -1 : 1)];
}
- (void)remove:(id)sender {
    NSInteger row = self.list.selectedRow;
    if (row < 0 || row >= (NSInteger)self.files.count) return;
    [self.files removeObjectAtIndex:row];
    [self reload:row];
}
- (void)insert:(NSArray<NSURL *> *)urls row:(NSInteger)row {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *problem = nil;
        NSArray *items = readItems(urls, &problem);
        if (!items.count || !SPSelectionTraits(items).printable)
            problem = problem ?: @"Choose downloaded images or PDFs.";
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self.window.visible || self.window.attachedSheet) return;
            if (problem) {
                [self showError:[NSError errorWithDomain:@"Spiral"
                                                    code:1
                                                userInfo:@{NSLocalizedDescriptionKey : problem}]];
                return;
            }
            NSUInteger index = std::clamp<NSInteger>(row, 0, self.files.count);
            [self.files insertObjects:items
                            atIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(index, items.count)]];
            [self reload:index];
        });
    });
}
- (void)add:(id)sender {
    NSOpenPanel *open = NSOpenPanel.openPanel;
    open.allowsMultipleSelection = YES;
    open.allowedContentTypes = @[ UTTypeImage, UTTypePDF ];
    [open beginSheetModalForWindow:self.window
                 completionHandler:^(NSModalResponse result) {
                     if (result == NSModalResponseOK) [self insert:open.URLs row:self.files.count];
                 }];
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    NSPasteboardItem *writer = fileWriter(self.files[row]);
    [writer setString:@(row).stringValue forType:@"io.spiral.pdf-row"];
    return writer;
}
- (NSDragOperation)tableView:(NSTableView *)table
                validateDrop:(id<NSDraggingInfo>)info
                 proposedRow:(NSInteger)row
       proposedDropOperation:(NSTableViewDropOperation)operation {
    [table setDropRow:row dropOperation:NSTableViewDropAbove];
    return info.draggingSourceOperationMask &
           (info.draggingSource == table ? NSDragOperationMove : NSDragOperationCopy);
}
- (BOOL)tableView:(NSTableView *)table
       acceptDrop:(id<NSDraggingInfo>)info
              row:(NSInteger)row
    dropOperation:(NSTableViewDropOperation)operation {
    if (info.draggingSource == table) {
        NSString *value = [info.draggingPasteboard stringForType:@"io.spiral.pdf-row"];
        if (!value) return NO;
        NSInteger from = value.integerValue;
        [self moveRow:from to:from < row ? row - 1 : row];
        return YES;
    }
    NSArray *urls =
        [info.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                               options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (!urls.count) return NO;
    [self insert:urls row:row];
    return YES;
}
- (void)save:(id)sender {
    NSArray<SPNode *> *items = self.files.copy;
    if (!items.count) return;
    NSSavePanel *save = NSSavePanel.savePanel;
    save.allowedContentTypes = @[ UTTypePDF ];
    save.directoryURL = items.firstObject.url.URLByDeletingLastPathComponent;
    save.nameFieldStringValue = items.count == 1 ? [items.firstObject.name.stringByDeletingPathExtension
                                                       stringByAppendingString:@" Export.pdf"]
                                                 : @"Combined.pdf";
    [save beginSheetModalForWindow:self.window
                 completionHandler:^(NSModalResponse result) {
                     if (result != NSModalResponseOK) return;
                     NSURL *destination = save.URL;
                     [self close];
                     dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                         SPChange *change = exportChange(items, destination, @"pdf");
                         dispatch_async(dispatch_get_main_queue(), ^{
                             [spiralApp() submit:@[ change ] title:@"Create PDF"];
                         });
                     });
                 }];
}
@end

@implementation SPWorkspace (Documents)
- (void)convertImages:(NSArray<SPNode *> *)items {
    [[SPImageForm new] present:self items:items];
}
- (void)createPDF:(NSArray<SPNode *> *)items {
    [[[SPPDFOrder alloc] initWithItems:items] present];
}
@end
