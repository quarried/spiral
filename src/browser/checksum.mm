#import "browser/workspace.hpp"

@implementation SPWorkspace (Checksum)
- (void)copyChecksums:(NSArray<SPNode *> *)items {
    NSPasteboard *board = spiralApp().fileBoard;
    NSInteger initial = board.changeCount;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Calculating SHA-256…";
    alert.informativeText =
        items.count == 1 ? items.firstObject.name : [NSString stringWithFormat:@"%@ files", number(items.count)];
    [alert addButtonWithTitle:@"Cancel"];
    NSProgress *task = [NSProgress discreteProgressWithTotalUnitCount:items.count];
    [alert beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse) {
                      [task cancel];
                  }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *lines = [NSMutableArray new];
        NSError *error = nil;
        for (SPNode *item in items) {
            if (task.cancelled) return;
            if (![item.identity isEqual:fileIdentity(item.url)]) {
                error = posixError(ESTALE);
                break;
            }
            NSString *hash = sha256(
                item.url,
                ^BOOL {
                    return task.cancelled;
                },
                &error);
            if (!hash) break;
            [lines addObject:items.count == 1 ? hash : [NSString stringWithFormat:@"%@  %@", hash, item.url.path]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (task.cancelled || !alert.window.sheetParent) return;
            [alert.window.sheetParent endSheet:alert.window];
            if (error || lines.count != items.count) {
                [self alert:@"Couldn’t calculate SHA-256" detail:error.localizedDescription ?: @"A file changed."];
                return;
            }
            if (initial != board.changeCount) {
                [self alert:@"The clipboard changed" detail:@"Choose Copy SHA-256 again to replace its contents."];
                return;
            }
            [board clearContents];
            [board setString:[lines componentsJoinedByString:@"\n"] forType:NSPasteboardTypeString];
        });
    });
}
@end
