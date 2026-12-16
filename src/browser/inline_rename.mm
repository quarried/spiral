#import "browser/workspace.hpp"

@implementation SPPane (InlineRename)
- (BOOL)beginRename {
    if (self.chosen.count != 1 || self.loading || self.editingItem) return NO;
    NSTextField *field = [self selectedLabel];
    if (!field.window) return NO;
    SPNode *item = self.chosen.firstObject;
    self.nameField = field;
    self.editingItem = item;
    field.editable = YES;
    field.drawsBackground = YES;
    field.backgroundColor = NSColor.textBackgroundColor;
    field.delegate = self;
    if (![field.window makeFirstResponder:field] || !field.currentEditor) {
        [self cancelRename];
        return NO;
    }
    NSString *stem = item.folder ? item.name : item.name.stringByDeletingPathExtension;
    [field.currentEditor setSelectedRange:NSMakeRange(0, stem.length ?: item.name.length)];
    return YES;
}

- (void)restoreLabel {
    NSTextField *field = self.nameField;
    field.delegate = nil;
    field.editable = NO;
    field.selectable = NO;
    field.drawsBackground = NO;
    field.stringValue = self.editingItem.name;
    [self endRename];
}

- (void)cancelRename {
    if (!self.editingItem) return;
    self.nameField.delegate = nil;
    [self.nameField abortEditing];
    [self restoreLabel];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)action {
    if (action != @selector(cancelOperation:)) return NO;
    [self cancelRename];
    [self focus];
    return YES;
}

- (void)controlTextDidEndEditing:(NSNotification *)note {
    if (note.object != self.nameField || !self.editingItem) return;
    SPNode *item = self.editingItem;
    NSString *name = self.nameField.stringValue;
    [self restoreLabel];
    NSInteger reason = [note.userInfo[@"NSTextMovement"] integerValue];
    if (reason == NSReturnTextMovement || reason == NSTabTextMovement) [self focus];
    if (reason == NSCancelTextMovement || [name isEqual:item.name]) return;
    if (!validName(name)) {
        [self.host alert:@"Invalid name" detail:@"Choose a file name without a slash."];
        return;
    }
    NSURL *dest = childURL(item.url.URLByDeletingLastPathComponent, name);
    [spiralApp() submit:@[ [SPChange action:SPMove node:item to:dest] ] title:@"Rename"];
}
@end
