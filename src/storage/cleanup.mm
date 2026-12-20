#import "storage/analyzer_private.hpp"
#import "files/duplicates.hpp"
#include "local_io.hpp"

struct TrashResult {
    TrashReceipt receipt;
    NSString *error = nil;
    BOOL moved = NO;
};

static bool retainMovedVersion(const struct stat &before, const struct stat &after) {
    // A rename can change ctime. The file’s identity and data revision must match.
    return before.st_dev == after.st_dev && before.st_ino == after.st_ino && before.st_mode == after.st_mode &&
           before.st_size == after.st_size && before.st_flags == after.st_flags &&
           before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec &&
           before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec;
}

static TrashResult moveToTrash(NSURL *source, dev_t device, ino_t inode, ino_t parent, SPDuplicateFile *keeper,
                               const Progress *progress, BOOL (^verified)(void),
                               BOOL (^verifiedInTrash)(NSURL *) = nil) {
    LocalIO local;
    TrashResult result;
    if (!canTrashOnDisk(source)) {
        result.error = @"This location can’t be moved to the Trash.";
        return result;
    }
    __block NSURL *trashed = nil;
    __block NSError *error = nil;
    __block BOOL moved = NO;
    __block struct stat expected{};
    NSError *coordinationError = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    void (^move)(NSURL *) = ^(NSURL *url) {
        LocalIO local;
        if (progress->cancel || ![url.path isEqual:source.path] || !canTrashOnDisk(url)) return;
        auto path = url.fileSystemRepresentation;
        NSURL *folder = url.URLByDeletingLastPathComponent;
        auto sameParent = [&] {
            struct stat st{};
            return !stat(folder.fileSystemRepresentation, &st) && st.st_dev == device && st.st_ino == parent;
        };
        struct stat current{};
        if (lstat(path, &expected) || expected.st_dev != device || expected.st_ino != inode || !sameParent() ||
            !verified() || lstat(path, &current) || !sameVersion(expected, current) || !sameParent() ||
            progress->cancel)
            return;
        moved = [files() trashItemAtURL:url resultingItemURL:&trashed error:&error];
    };
    if (keeper) {
        NSURL *keptURL = keeper.url;
        [coordinator coordinateReadingItemAtURL:keptURL
                                        options:NSFileCoordinatorReadingWithoutChanges
                               writingItemAtURL:source
                                        options:NSFileCoordinatorWritingForDeleting
                                          error:&coordinationError
                                     byAccessor:^(NSURL *kept, NSURL *url) {
                                         if ([kept.path isEqual:keptURL.path]) move(url);
                                     }];
    } else {
        [coordinator coordinateWritingItemAtURL:source
                                        options:NSFileCoordinatorWritingForDeleting
                                          error:&coordinationError
                                     byAccessor:move];
    }
    if (!moved) {
        result.error =
            (coordinationError ?: error).localizedDescription
                ?: @"The item changed since the scan or a folder could not be verified. Rescan before moving it.";
        return result;
    }
    result.moved = YES;
    struct stat st{};
    if (trashed && !lstat(trashed.fileSystemRepresentation, &st)) {
        TrashReceipt observed{trashed, source, st.st_dev, st.st_ino, parent};
        struct stat current{};
        bool sameItem = st.st_dev == expected.st_dev && st.st_ino == expected.st_ino;
        if (retainMovedVersion(expected, st) && (!keeper || keeper.unchanged) &&
            (!verifiedInTrash || verifiedInTrash(trashed)) && !lstat(trashed.fileSystemRepresentation, &current) &&
            sameVersion(st, current)) {
            result.receipt = observed;
        } else if (sameItem && !observed.restore()) {
            result.moved = NO;
            result.error =
                @"An item changed during the move. The trashed item was returned to its original location.";
        } else {
            if (sameItem) result.receipt = observed;
            result.error = [NSString stringWithFormat:@"The item changed while moving to Trash and could not be "
                                                      @"returned. Check “%@” in Trash.",
                                                      trashed.lastPathComponent];
        }
    } else {
        result.error = @"Moved to Trash. Spiral couldn’t verify the item there, so Undo is unavailable.";
    }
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
    else {
        const char *oldName = source.lastPathComponent.fileSystemRepresentation;
        const char *newName = destination.lastPathComponent.fileSystemRepresentation;
        if (renameatx_np(from, oldName, to, newName, RENAME_EXCL) != 0) {
            problem = posixError(errno).localizedDescription;
        } else {
            struct stat restored{};
            if (fstatat(to, newName, &restored, AT_SYMLINK_NOFOLLOW) || restored.st_dev != device ||
                restored.st_ino != inode)
                problem = @"The item changed during Undo. Check the original folder and Trash.";
        }
    }
    if (from >= 0) close(from);
    if (to >= 0) close(to);
    return problem;
}

@implementation SPAnalyzer (Cleanup)
- (std::shared_ptr<Progress>)beginVerification:(uint64_t)total {
    self.moving = YES;
    _previousSubtitle = self.window.subtitle;
    auto progress = _verification = std::make_shared<Progress>();
    self.stopVerification.enabled = YES;
    [self.window.toolbar validateVisibleItems];
    void (^updateCount)(NSTimer *) = ^(NSTimer *) {
        if (self.detached || progress->cancel) return;
        self.stopVerification.hidden = NO;
        self.window.subtitle =
            [NSString stringWithFormat:@"Checking %@ of %@", number(progress->entries), number(total)];
    };
    self.timer = [NSTimer scheduledTimerWithTimeInterval:.25 repeats:YES block:updateCount];
    return progress;
}
- (void)endVerification {
    [self.timer invalidate];
    self.timer = nil;
    self.stopVerification.hidden = YES;
    if (!self.detached) self.window.subtitle = _previousSubtitle;
    _previousSubtitle = nil;
    _verification.reset();
    self.moving = NO;
    [self.window.toolbar validateVisibleItems];
}
- (void)removeFromScan:(const Entry *)item parent:(const Directory *)parent {
    [self selectOwner:nullptr entry:nullptr];
    [self.map invalidateMap];
    listing.clear();
    highlight = nullptr;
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

- (void)rememberTrash:(const std::vector<TrashReceipt> &)receipts {
    if (receipts.empty()) return;
    if (_undo.size() == 32) _undo.erase(_undo.begin());
    _undo.push_back(receipts);
}
- (void)noteChange:(NSURL *)url {
    NSString *path = url.URLByDeletingLastPathComponent.path;
    NSString *root = self.rootURL.path;
    if (!path || !root) return;
    NSString *prefix = [root hasSuffix:@"/"] ? root : [root stringByAppendingString:@"/"];
    if ([root isEqual:@"/System/Volumes/Data"] && ![path isEqual:root] && ![path hasPrefix:prefix] &&
        ![path hasPrefix:@"/Volumes/"] && ![path isEqual:@"/Volumes"])
        path = [root stringByAppendingPathComponent:path];
    if ([path isEqual:root] || [path hasPrefix:prefix]) {
        [_pendingFolders addObject:path];
        self.refreshPending = YES;
    }
}
- (void)moveItem:(const Entry *)item parent:(const Directory *)parent source:(NSURL *)source {
    auto scan = snapshot;
    auto progress = [self beginVerification:item->folder ? 2 * (item->folder->descendants + 1) : 1];
    dispatch_async(_scans, ^{
        BOOL (^checkInTrash)(NSURL *) = nil;
        if (item->folder) {
            checkInTrash = ^BOOL(NSURL *trashed) {
                return unchangedInTrash(*scan, *parent, *item, trashed.fileSystemRepresentation, progress.get());
            };
        }
        TrashResult result = moveToTrash(
            source, scan->device, item->inode, parent->inode, nil, progress.get(),
            ^BOOL {
                return unchangedForCleanup(*scan, *parent, *item, progress.get());
            },
            checkInTrash);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self endVerification];
            [self noteChange:source];
            if (result.receipt.source) {
                [self rememberTrash:{result.receipt}];
                [self noteChange:result.receipt.source];
            }
            if (result.error) {
                if (!progress->cancel || result.moved) [self error:result.error];
                [self refreshIfNeeded];
                return;
            }
            [self record:@"trash" detail:@""];
            [self removeFromScan:item parent:parent];
            [self refreshIfNeeded];
        });
    });
}

- (BOOL)canTrashSelection {
    if (!selection || !snapshot || !owner || self.moving || self.detached || _progress || _report ||
        !owner->fullyLocal(*selection))
        return NO;
    NSURL *url = [NSURL fileURLWithPath:native(pathOf(*snapshot, *owner, selection))
                            isDirectory:!!selection->folder];
    return canTrashPath(url) && !isTrashLocation(url);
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

- (void)trashDuplicates:(NSArray<SPDuplicateFile *> *)items keeping:(NSArray<SPDuplicateFile *> *)keepers {
    if (!items.count || items.count != keepers.count || self.moving || self.detached || _progress || _report)
        return;
    auto progress = [self beginVerification:items.count];
    dispatch_async(_scans, ^{
        std::vector<TrashReceipt> receipts;
        NSString *problem = nil;
        NSUInteger moved = 0;
        for (NSUInteger i = 0; i < items.count && !progress->cancel; ++i) {
            @autoreleasepool {
                progress->entries = i + 1;
                SPDuplicateFile *file = items[i], *keep = keepers[i];
                TrashResult result =
                    moveToTrash(file.url, file.device, file.inode, file.parent, keep, progress.get(), ^BOOL {
                        return [file matches:keep
                                   cancelled:^BOOL {
                                       return progress->cancel.load();
                                   }] &&
                               !progress->cancel;
                    });
                if (result.moved) ++moved;
                if (result.receipt.source) receipts.push_back(result.receipt);
                if (result.error) {
                    if (!progress->cancel || result.moved) problem = result.error;
                    break;
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self endVerification];
            [self rememberTrash:receipts];
            for (NSUInteger i = 0; i < moved; ++i) [self noteChange:items[i].url];
            for (const auto &receipt : receipts) [self noteChange:receipt.source];
            if (moved) [self record:@"trash-duplicates" detail:number(moved)];
            if (problem)
                [self error:[NSString stringWithFormat:@"%@ of %@ moved to Trash. %@", number(moved),
                                                       number(items.count), problem]];
            if (!self.detached && (moved || problem)) [self refresh:nil];
        });
    });
}

- (void)restore:(id)sender {
    if (![self enabled:@selector(restore:)]) return;
    auto receipts = std::move(_undo.back());
    _undo.pop_back();
    self.moving = YES;
    [self.window.toolbar validateVisibleItems];
    dispatch_async(_scans, ^{
        LocalIO local;
        NSString *error = nil;
        std::vector<TrashReceipt> failed;
        for (const auto &receipt : receipts) {
            if (NSString *problem = receipt.restore()) {
                error = problem;
                failed.push_back(receipt);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.moving = NO;
            if (!failed.empty()) [self rememberTrash:failed];
            for (const auto &receipt : receipts) {
                [self noteChange:receipt.destination];
                [self noteChange:receipt.source];
            }
            if (error) [self error:error];
            if (failed.size() < receipts.size()) [self record:@"restore" detail:@""];
            [self.window.toolbar validateVisibleItems];
            [self refreshIfNeeded];
        });
    });
}
@end
