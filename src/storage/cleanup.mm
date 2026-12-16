#import "storage/analyzer_private.hpp"
#import "app/application.hpp"
#import "network/network.hpp"

struct TrashResult {
    TrashReceipt receipt;
    SPChange *change = nil;
    NSString *error = nil;
};

static TrashResult moveToTrash(NSURL *source, const Scan &scan, const Directory &parent, const Entry &item) {
    TrashResult result;
    if (!canTrashOnDisk(source)) {
        result.error = @"This location can’t be moved to the Trash.";
        return result;
    }
    SPChange *change = [SPChange new];
    change.action = SPTrash;
    change.identity = fileIdentity(source);
    change.source = browserLocation(source, change.identity);
    __block NSURL *trashed = nil;
    __block NSError *error = nil;
    __block BOOL moved = NO;
    NSError *coordinationError = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator coordinateWritingItemAtURL:source
                                    options:NSFileCoordinatorWritingForDeleting
                                      error:&coordinationError
                                 byAccessor:^(NSURL *url) {
                                     if ([url.path isEqual:source.path] && unchangedForCleanup(scan, parent, item))
                                         moved = [files() trashItemAtURL:url
                                                        resultingItemURL:&trashed
                                                                   error:&error];
                                 }];
    if (!moved) {
        result.error =
            (coordinationError ?: error).localizedDescription
                ?: @"The item changed since the scan or a folder could not be verified. Rescan before moving it.";
        return result;
    }
    result.change = change;
    struct stat st{};
    if (trashed && lstat(trashed.fileSystemRepresentation, &st) == 0 && uint64_t(st.st_dev) == scan.device &&
        st.st_ino == item.inode)
        result.receipt = {trashed, source, st.st_dev, st.st_ino, parent.inode};
    return result;
}

NSString *TrashReceipt::restore() const {
    const int flags = O_SEARCH | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY;
    int from = open(source.URLByDeletingLastPathComponent.fileSystemRepresentation, flags);
    int to = open(destination.URLByDeletingLastPathComponent.fileSystemRepresentation, flags);
    struct stat dir{}, item{};
    NSString *problem = nil;
    if (from < 0 || to < 0 || fstat(to, &dir) != 0 || dir.st_dev != device || dir.st_ino != parent)
        problem = @"The original folder or Trash has changed or moved.";
    else if (fstatat(from, source.lastPathComponent.fileSystemRepresentation, &item, AT_SYMLINK_NOFOLLOW) != 0 ||
             item.st_dev != device || item.st_ino != inode)
        problem = @"The item in Trash has changed or moved.";
    else if (renameatx_np(from, source.lastPathComponent.fileSystemRepresentation, to,
                          destination.lastPathComponent.fileSystemRepresentation, RENAME_EXCL) != 0)
        problem = posixError(errno).localizedDescription;
    if (from >= 0) close(from);
    if (to >= 0) close(to);
    return problem;
}

@implementation SPAnalyzer (Cleanup)
- (void)removeFromScan:(const Entry *)item parent:(const Directory *)parent {
    [self selectOwner:nullptr entry:nullptr];
    [self.map invalidateMap];
    listing.clear();
    highlight = nullptr;
    _back.clear();
    _forward.clear();
    if (containsLinks(*item)) {
        snapshot->needsFullScan = true;
        [self refresh:nil];
        return;
    }
    auto *removed = removeEntry(*const_cast<Directory *>(parent), item).release();
    if (removed)
        dispatch_async(_scans, ^{
            delete removed;
        });
    [self showFolder];
}

- (void)moveItem:(const Entry *)item parent:(const Directory *)parent source:(NSURL *)source {
    auto scan = snapshot;
    dispatch_async(_scans, ^{
        TrashResult result = moveToTrash(source, *scan, *parent, *item);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.moving = NO;
            if (result.error) {
                [self error:result.error];
                [self.window.toolbar validateVisibleItems];
                [self refreshIfNeeded];
                return;
            }
            self->_undo = result.receipt;
            [self.browser reconcileBrowser:@[ result.change ] owner:nil];
            [self record:@"trash" detail:@""];
            NSString *root = self.rootURL.path;
            NSString *trash = result.receipt.source.path;
            if ([trash hasPrefix:[root stringByAppendingString:@"/"]] ||
                ([root isEqual:@"/System/Volumes/Data"] && ![trash hasPrefix:@"/Volumes/"]))
                self.refreshPending = YES;
            [self removeFromScan:item parent:parent];
            [self refreshIfNeeded];
            if (!result.receipt.source)
                [self error:@"Moved to Trash. Spiral couldn’t verify the item there, so Undo is unavailable."];
        });
    });
}

- (BOOL)canTrashSelection {
    if (!selection || !snapshot || !owner || self.moving || self.detached || _progress) return NO;
    NSURL *url = [NSURL fileURLWithPath:native(pathOf(*snapshot, *owner, selection))
                            isDirectory:!!selection->folder];
    NSDictionary *volume = volumeContaining(self.browser.volumes, url.path);
    return canRelocate(url) && !isTrashLocation(url) && ![volume[@"readOnly"] boolValue] &&
           ![volume[@"path"] isEqual:url.path];
}
- (void)trash:(id)sender {
    if (!self.canTrashSelection) return;
    auto scan = snapshot;
    auto *parent = owner;
    auto *item = selection;
    NSURL *source = [NSURL fileURLWithPath:native(pathOf(*scan, *parent, item)) isDirectory:!!item->folder];
    NSAlert *confirm = [NSAlert new];
    confirm.messageText = [NSString stringWithFormat:@"Move “%@” to the Trash?", source.lastPathComponent];
    confirm.informativeText = [NSString stringWithFormat:@"%@\n%@ on disk%@", source.path,
                                                         sizeText(scan->sizeOf(*item, Measure::Allocated)),
                                                         item->folder ? @" · Includes enclosed items" : @""];
    if (containsLinks(*item))
        confirm.informativeText = [confirm.informativeText
            stringByAppendingString:@"\nHard links share storage. Moving this item may not free that space."];
    [confirm addButtonWithTitle:@"Cancel"];
    [confirm addButtonWithTitle:@"Move to Trash"].hasDestructiveAction = YES;
    self.moving = YES;
    [confirm beginSheetModalForWindow:self.window
                    completionHandler:^(NSModalResponse response) {
                        if (response == NSAlertSecondButtonReturn && self->snapshot == scan && !self.detached)
                            [self moveItem:item parent:parent source:source];
                        else {
                            self.moving = NO;
                            [self.window.toolbar validateVisibleItems];
                            [self refreshIfNeeded];
                        }
                    }];
}

- (void)undoAction:(id)sender {
    if (self.search.currentEditor)
        [self.search.currentEditor.undoManager undo];
    else
        [self restore:sender];
}

- (void)restore:(id)sender {
    if (!_undo.source || self.moving || _progress) return;
    TrashReceipt receipt = _undo;
    self.moving = YES;
    dispatch_async(_scans, ^{
        NSString *error = receipt.restore();
        SPChange *change = [SPChange new];
        if (!error) {
            change.action = SPMove;
            change.source = receipt.source;
            change.identity = fileIdentity(receipt.destination);
            change.destination = browserLocation(receipt.destination, change.identity);
            change.output = [SPNode read:change.destination];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.moving = NO;
            if (error) {
                [self error:error];
                [self refreshIfNeeded];
                return;
            }
            self->_undo = {};
            [self.browser reconcileBrowser:@[ change ] owner:nil];
            [self record:@"restore" detail:@""];
            if (self->snapshot) self->snapshot->needsFullScan = true;
            [self refresh:nil];
        });
    });
}
@end
