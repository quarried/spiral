#import "browser/utility.hpp"
#import "files/rename.hpp"

@interface SPRename : NSObject <NSTextFieldDelegate, NSTableViewDelegate, NSTableViewDataSource>
@property NSPanel *panel;
@property NSPopUpButton *mode, *digits;
@property NSTextField *text, *replacement, *start, *summary;
@property NSStackView *fields;
@property NSTableView *preview;
@property NSArray<SPNode *> *items;
@property NSButton *accept;
@property SPRenamePlan *plan;
@property NSProgress *pending;
@end

@implementation SPRename
- (id<NSPasteboardWriting>)tableView:(NSTableView *)table pasteboardWriterForRow:(NSInteger)row {
    if (row < 0 || row >= [self numberOfRowsInTableView:table]) return nil;
    return fileWriter(self.items[row]);
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table {
    return self.items.count;
}
- (NSView *)tableView:(NSTableView *)table viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    SPNode *item = self.items[row];
    NSString *name = self.plan.names[row] ?: item.name;
    NSString *issue = self.plan.issues[@(row)];
    BOOL prior = [column.identifier isEqual:@"before"];
    BOOL status = [column.identifier isEqual:@"status"];
    NSString *text = prior ? item.name : status ? (issue ?: @"") : name;
    NSTextField *field = label(text, status ? 11 : 12, prior || [name isEqual:item.name]);
    if (issue && !prior) field.textColor = NSColor.systemRedColor;
    field.toolTip = prior ? item.url.path : text;
    return centeredCell(field);
}
- (void)controlTextDidChange:(NSNotification *)note {
    [self update:nil];
}
- (void)update:(id)sender {
    auto mode = (SPRenameMode)self.mode.indexOfSelectedItem;
    self.replacement.hidden = mode != SPReplaceText && mode != SPRegularExpression;
    self.start.hidden = self.digits.hidden = mode != SPNumberFiles;
    self.fields.hidden = mode == SPLowercase || mode == SPUppercase || mode == SPTitleCase;
    self.text.placeholderString = mode == SPReplaceText         ? @"Find"
                                  : mode == SPNumberFiles       ? @"Base name"
                                  : mode == SPChangeExtension   ? @"Extension"
                                  : mode == SPRegularExpression ? @"Pattern"
                                                                : @"Text";
    self.replacement.placeholderString = mode == SPRegularExpression ? @"Replacement" : @"Replace with";
    [self.pending cancel];
    self.accept.enabled = NO;
    self.summary.textColor = NSColor.secondaryLabelColor;
    self.summary.stringValue = @"Checking names…";
    SPRenameRule rule{mode, self.text.stringValue, self.replacement.stringValue,
                      std::clamp<NSInteger>(self.start.integerValue, 0, 999999999),
                      self.digits.indexOfSelectedItem + 1};
    NSProgress *request = self.pending = [NSProgress discreteProgressWithTotalUnitCount:1];
    NSArray *items = self.items;
    __weak SPRename *weak = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, sender ? 0 : 90 * NSEC_PER_MSEC),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                       if (request.cancelled) return;
                       SPRenamePlan *plan = [[SPRenamePlan alloc] initWithItems:items
                                                                           rule:rule
                                                                      cancelled:^BOOL {
                                                                          return request.cancelled;
                                                                      }];
                       dispatch_async(dispatch_get_main_queue(), ^{
                           if (!request.cancelled) [weak display:plan];
                       });
                   });
}
- (void)display:(SPRenamePlan *)plan {
    self.plan = plan;
    [self.preview tableColumnWithIdentifier:@"status"].hidden = !plan.issues.count;
    if (plan.problem || plan.issues.count) {
        self.summary.textColor = NSColor.systemRedColor;
        self.summary.stringValue =
            plan.problem
                ?: [NSString stringWithFormat:@"%@ %@ to resolve", number(plan.issues.count),
                                              plan.issues.count == 1 ? @"conflict" : @"conflicts"];
    } else {
        self.summary.stringValue =
            plan.changes.count ? [NSString stringWithFormat:@"%@ of %@ names will change",
                                                            number(plan.changes.count), number(self.items.count)]
                               : @"No names will change";
    }
    self.accept.enabled = plan.changes.count > 0;
    [self.preview reloadData];
}
- (void)finish:(NSButton *)button {
    [self.panel.sheetParent endSheet:self.panel returnCode:button.tag];
}
- (NSTableView *)makePreview {
    SPInspectionTable *table = [SPInspectionTable new];
    __weak SPRename *weak = self;
    table.fileAt = ^SPNode *(NSInteger row, NSString *) {
        return weak.items[row];
    };
    table.style = NSTableViewStyleInset;
    table.rowHeight = 25;
    table.allowsColumnReordering = NO;
    table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    for (NSString *key in @[ @"before", @"after", @"status" ]) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:key];
        column.title = [key isEqual:@"before"] ? @"Current Name" : [key isEqual:@"after"] ? @"New Name" : @"";
        if ([key isEqual:@"status"]) {
            column.width = 110;
            column.resizingMask = NSTableColumnNoResizing;
        } else {
            column.width = 230;
            column.minWidth = 90;
        }
        [table addTableColumn:column];
    }
    table.delegate = self;
    table.dataSource = self;
    [table setAccessibilityLabel:@"Rename preview"];
    return table;
}
- (void)present:(SPWorkspace *)host items:(NSArray<SPNode *> *)items {
    self.items = items;
    CGFloat height = 190 + 25 * MIN(12, MAX(2, items.count));
    self.panel = [[SPInspectionPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 644, height)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView |
                            NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.panel.minSize = NSMakeSize(508, 240);
    self.panel.titlebarAppearsTransparent = YES;
    self.panel.titleVisibility = NSWindowTitleHidden;
    self.panel.title = [NSString stringWithFormat:@"Rename %@ Items", number(items.count)];
    NSTextField *title = label(self.panel.title, 16);
    title.font = [NSFont systemFontOfSize:16 weight:NSFontWeightSemibold];
    self.mode = [NSPopUpButton new];
    [self.mode addItemsWithTitles:@[
        @"Replace Text", @"Add Prefix", @"Add Suffix", @"Name and Counter", @"Lowercase", @"Uppercase",
        @"Title Case", @"Change Extension", @"Regular Expression"
    ]];
    self.text = [NSTextField textFieldWithString:@""];
    self.replacement = [NSTextField textFieldWithString:@""];
    self.start = [NSTextField textFieldWithString:@"1"];
    self.start.placeholderString = @"Start at";
    self.start.toolTip = @"First number in the sequence";
    [self.start.widthAnchor constraintEqualToConstant:86].active = YES;
    self.digits = [NSPopUpButton new];
    [self.digits
        addItemsWithTitles:@[ @"1 digit", @"2 digits", @"3 digits", @"4 digits", @"5 digits", @"6 digits" ]];
    [self.digits selectItemAtIndex:2];
    self.digits.toolTip = @"Minimum number of digits, padded with zeros";
    for (NSPopUpButton *button in @[ self.mode, self.digits ]) {
        button.target = self;
        button.action = @selector(update:);
    }
    for (NSTextField *v in @[ self.text, self.replacement, self.start ]) v.delegate = self;
    self.fields = stack(@[ self.text, self.replacement, self.start, self.digits ], NO, 10);
    NSLayoutConstraint *split = [self.text.widthAnchor constraintEqualToAnchor:self.replacement.widthAnchor];
    split.priority = NSLayoutPriorityDefaultLow + 1;
    split.active = YES;
    self.preview = [self makePreview];
    self.summary = label(@"", 12, YES);
    self.accept = [NSButton buttonWithTitle:@"Rename" target:self action:@selector(finish:)];
    self.accept.keyEquivalent = @"\r";
    self.accept.tag = NSModalResponseOK;
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(finish:)];
    cancel.keyEquivalent = @"\e";
    cancel.tag = NSModalResponseCancel;
    NSStackView *body = stack(
        @[
            stack(@[ title, [NSView new], self.mode ]), self.fields, scroller(self.preview),
            stack(@[ self.summary, [NSView new], cancel, self.accept ])
        ],
        YES, 14, 18);
    body.edgeInsets = NSEdgeInsetsMake(20, 18, 16, 18);
    pin(body, self.panel.contentView);
    self.panel.initialFirstResponder = self.text;
    [self update:self.mode];
    [host.window beginSheet:self.panel
          completionHandler:^(NSModalResponse result) {
              [self.pending cancel];
              self.panel = nil;
              if (result == NSModalResponseOK && self.accept.enabled)
                  [spiralApp() submit:self.plan.changes title:@"Rename"];
          }];
}
@end

@implementation SPWorkspace (Rename)
- (void)renameBatch:(NSArray<SPNode *> *)items {
    [[SPRename new] present:self items:items];
}
@end
