#import "browser/forms.hpp"

@implementation SPForm
- (instancetype)init {
    if (!(self = [super initWithContentRect:NSMakeRect(0, 0, 396, 146)
                                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView
                                    backing:NSBackingStoreBuffered
                                      defer:NO]))
        return nil;
    self.titleVisibility = NSWindowTitleHidden;
    self.titlebarAppearsTransparent = YES;
    return self;
}
- (void)cancelOperation:(id)sender {
    [self.sheetParent endSheet:self returnCode:NSAlertSecondButtonReturn];
}
- (void)apply:(id)sender {
    if ([self makeFirstResponder:nil]) [self.sheetParent endSheet:self returnCode:NSAlertFirstButtonReturn];
}
- (void)showIn:(NSWindow *)window
         title:(NSString *)title
        detail:(NSString *)detail
      controls:(NSArray<NSView *> *)controls
        action:(NSString *)action
        accept:(dispatch_block_t)accept {
    if (!window || window.attachedSheet) return;
    self.title = title;
    NSTextField *heading = label(title, 14);
    heading.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    NSMutableArray *rows = [NSMutableArray arrayWithObject:heading];
    if (detail.length) {
        NSTextField *explanation = [NSTextField wrappingLabelWithString:detail];
        explanation.textColor = NSColor.secondaryLabelColor;
        explanation.font = [NSFont systemFontOfSize:12];
        explanation.maximumNumberOfLines = 3;
        explanation.preferredMaxLayoutWidth = 356;
        explanation.toolTip = detail;
        [rows addObject:explanation];
    }
    [rows addObjectsFromArray:controls];
    NSButton *cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelOperation:)];
    NSButton *ok = [NSButton buttonWithTitle:action target:self action:@selector(apply:)];
    [ok.widthAnchor constraintGreaterThanOrEqualToConstant:74].active = YES;
    cancel.keyEquivalent = @"\e";
    ok.keyEquivalent = @"\r";
    [rows addObject:stack(@[ [NSView new], cancel, ok ], NO, 8)];
    NSStackView *body = stack(rows, YES, 10, 20);
    body.edgeInsets = NSEdgeInsetsMake(20, 20, 16, 20);
    if (detail.length) [body setCustomSpacing:4 afterView:heading];
    [body setCustomSpacing:14 afterView:controls.lastObject];
    [body.widthAnchor constraintEqualToConstant:396].active = YES;
    [self setContentSize:body.fittingSize];
    pin(body, self.contentView);
    self.initialFirstResponder = controls.firstObject;
    [window beginSheet:self
        completionHandler:^(NSModalResponse response) {
            if (response == NSAlertFirstButtonReturn) accept();
        }];
}
@end

void promptForText(NSWindow *window, NSString *title, NSString *detail, NSString *initial, NSString *action,
                   void (^completion)(NSString *)) {
    NSTextField *field = [NSTextField textFieldWithString:initial ?: @""];
    [field setAccessibilityLabel:title];
    field.identifier = @"entry";
    field.usesSingleLineMode = YES;
    field.controlSize = NSControlSizeLarge;
    field.font = [NSFont systemFontOfSize:13];
    [field setContentCompressionResistancePriority:240 forOrientation:NSLayoutConstraintOrientationHorizontal];
    SPForm *form = [SPForm new];
    [form showIn:window
           title:title
          detail:detail
        controls:@[ field ]
          action:action
          accept:^{
              completion(field.stringValue);
          }];
    [field selectText:nil];
    if ([action isEqual:@"Rename"] && initial.pathExtension.length)
        [field.currentEditor setSelectedRange:NSMakeRange(0, initial.stringByDeletingPathExtension.length)];
}

@interface SPTagForm : SPForm <NSTokenFieldDelegate>
@property NSTokenField *tokens;
@property NSButton *replace;
@property NSArray<NSString *> *choices;
@end

@implementation SPTagForm
- (NSArray *)tokenField:(NSTokenField *)field
    completionsForSubstring:(NSString *)text
               indexOfToken:(NSInteger)index
        indexOfSelectedItem:(NSInteger *)selected {
    NSMutableArray *matches = [NSMutableArray new];
    for (NSString *tag in self.choices)
        if ([tag localizedStandardContainsString:text]) [matches addObject:tag];
    return matches;
}
- (NSArray *)tokenField:(NSTokenField *)field shouldAddObjects:(NSArray *)objects atIndex:(NSUInteger)index {
    NSMutableOrderedSet *tags = [NSMutableOrderedSet new];
    for (id object in objects) {
        if (![object isKindOfClass:NSString.class]) continue;
        NSString *tag = [object stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (tag.length) [tags addObject:tag];
    }
    return tags.array;
}
- (void)toggleTag:(NSButton *)sender {
    [self makeFirstResponder:nil];
    NSMutableOrderedSet *tags = [NSMutableOrderedSet orderedSetWithArray:self.tokens.objectValue ?: @[]];
    NSString *tag = sender.identifier;
    if ([tags containsObject:tag])
        [tags removeObject:tag];
    else
        [tags addObject:tag];
    self.tokens.objectValue = tags.array;
    [self makeFirstResponder:self.tokens];
}
- (void)present:(NSWindow *)parent changes:(NSArray<SPChange *> *)changes common:(NSArray<NSString *> *)common {
    NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSetWithArray:[prefs() arrayForKey:@"Tags"] ?: @[]];
    for (SPChange *change in changes) [all addObjectsFromArray:change.expectedTags];
    self.choices = all.array;
    self.tokens = [NSTokenField new];
    self.tokens.delegate = self;
    self.tokens.objectValue = common;
    self.tokens.placeholderString = @"Add a tag";
    self.tokens.tokenStyle = NSTokenStyleRounded;
    self.tokens.controlSize = NSControlSizeLarge;
    self.tokens.completionDelay = .12;
    self.tokens.identifier = @"tags";
    [self.tokens setAccessibilityLabel:@"Tags"];
    [self.tokens setContentCompressionResistancePriority:240
                                          forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSMutableArray *controls = [NSMutableArray arrayWithObject:self.tokens];
    NSMutableArray *palette = [NSMutableArray new];
    for (NSString *tag in self.choices) {
        if (palette.count == 9) break;
        if ([tagColor(tag) isEqual:NSColor.secondaryLabelColor]) continue;
        NSButton *button = [NSButton buttonWithImage:tagSymbol(tag) target:self action:@selector(toggleTag:)];
        button.identifier = tag;
        button.bordered = NO;
        button.toolTip = [@"Toggle " stringByAppendingString:tag];
        [button setAccessibilityLabel:button.toolTip];
        [button.widthAnchor constraintEqualToConstant:23].active = YES;
        [palette addObject:button];
    }
    if (palette.count) {
        [palette addObject:[NSView new]];
        [controls addObject:stack(palette, NO, 4)];
    }
    BOOL multiple = changes.count > 1;
    if (multiple) {
        self.replace = [NSButton checkboxWithTitle:@"Replace all tags, including unshared tags"
                                            target:nil
                                            action:nil];
        [controls addObject:self.replace];
    }
    NSString *title =
        multiple ? [NSString stringWithFormat:@"Tags for %@ Items", number(changes.count)] : @"Edit Tags";
    NSString *detail = multiple ? @"Shared tags" : leaf(changes.firstObject.source);
    [self showIn:parent
           title:title
          detail:detail
        controls:controls
          action:@"Apply"
          accept:^{
              NSArray *tags = [NSOrderedSet orderedSetWithArray:self.tokens.objectValue ?: @[]].array;
              NSMutableOrderedSet *saved =
                  [NSMutableOrderedSet orderedSetWithArray:[prefs() arrayForKey:@"Tags"] ?: @[]];
              [saved addObjectsFromArray:tags];
              [prefs() setObject:saved.array forKey:@"Tags"];
              [spiralApp() reloadSidebars];
              NSMutableArray *plan = [NSMutableArray new];
              for (SPChange *change in changes) {
                  NSMutableOrderedSet *updated = [NSMutableOrderedSet orderedSetWithArray:change.expectedTags];
                  if (self.replace.state == NSControlStateValueOn)
                      [updated removeAllObjects];
                  else
                      [updated removeObjectsInArray:common];
                  [updated addObjectsFromArray:tags];
                  if ([updated.set isEqual:[NSSet setWithArray:change.expectedTags]]) continue;
                  change.tags = updated.array;
                  [plan addObject:change];
              }
              [spiralApp() submit:plan title:@"Edit Tags"];
          }];
}
@end

void editTags(NSWindow *window, NSArray<SPNode *> *items) {
    if (!items.count || window.attachedSheet) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *changes = [NSMutableArray new];
        NSMutableOrderedSet *common = nil;
        NSError *error = nil;
        for (SPNode *node in items) {
            NSURL *fresh = [NSURL fileURLWithPath:node.url.path isDirectory:node.folder];
            NSArray *tags = nil;
            if (![fresh getResourceValue:&tags forKey:NSURLTagNamesKey error:&error]) break;
            if (!common)
                common = [NSMutableOrderedSet orderedSetWithArray:tags ?: @[]];
            else
                [common intersectSet:[NSSet setWithArray:tags ?: @[]]];
            SPChange *change = [SPChange action:SPTags node:node to:nil];
            change.expectedTags = tags ?: @[];
            [changes addObject:change];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (window.attachedSheet || !window.visible) return;
            if (changes.count == items.count)
                [[SPTagForm new] present:window changes:changes common:common.array];
            else
                [[NSAlert alertWithError:error ?: posixError(EIO)] beginSheetModalForWindow:window
                                                                          completionHandler:nil];
        });
    });
}
