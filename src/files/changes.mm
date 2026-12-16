#import "files/archives.hpp"
#import "files/document.hpp"
#import "files/verification.hpp"
#import "files/staging.hpp"
#include <fcntl.h>
#include <optional>
#include <unistd.h>

static NSError *failure(NSString *reason) {
    return [NSError errorWithDomain:@"Spiral" code:1 userInfo:@{NSLocalizedDescriptionKey : reason}];
}
static BOOL exclusiveMove(NSURL *from, NSURL *to, NSError **error) {
    if (renamex_np(from.fileSystemRepresentation, to.fileSystemRepresentation, RENAME_EXCL) == 0) return YES;
    int code = errno;
    // Some network volumes don't implement renamex_np. NSFileManager also rejects occupied destinations.
    if (code == ENOTSUP || code == ENOSYS) return [files() moveItemAtURL:from toURL:to error:error];
    if (error) *error = posixError(code);
    return NO;
}

static BOOL changeCase(NSURL *from, NSURL *to, NSString *identity, NSError **error) {
    NSURL *temporary = childURL(from.URLByDeletingLastPathComponent,
                                [@".spiral-" stringByAppendingString:NSUUID.UUID.UUIDString]);
    if (!exclusiveMove(from, temporary, error)) return NO;
    if (![identity isEqual:fileIdentity(temporary)]) {
        if (error)
            *error = failure([@"The item changed while renaming. Check " stringByAppendingString:temporary.path]);
        return NO;
    }
    if (exclusiveMove(temporary, to, error)) return YES;
    if (!exclusiveMove(temporary, from, nil) && error)
        *error = failure([@"The name became unavailable. The item is at " stringByAppendingString:temporary.path]);
    return NO;
}

@interface SPChange (StagedTransfer)
- (BOOL)copyOnTargetVolume:(BOOL)moving error:(NSError **)error;
@end

@implementation SPChange {
    std::optional<FileVersion> _incoming;
    NSData *_incomingContents;
}
- (BOOL)expectsUndo {
    return YES;
}
+ (instancetype)action:(SPAction)action node:(SPNode *)item to:(NSURL *)target {
    SPChange *change = [self new];
    change.action = action;
    change.source = item.url;
    change.identity = item.identity;
    change.sourceParentIdentity = directoryIdentity(item.url.URLByDeletingLastPathComponent);
    change.destination = target;
    change.parentIdentity = directoryIdentity(target.URLByDeletingLastPathComponent);
    return change;
}
- (BOOL)recordIncoming:(NSURL *)item error:(NSError **)error {
    struct stat st{};
    _incoming.reset();
    _incomingContents = nil;
    if (!awaitTransfer(self.progress)) {
        if (error) *error = posixError(ECANCELED);
        return NO;
    }
    if (lstat(item.fileSystemRepresentation, &st)) {
        if (error) *error = posixError(errno);
        return NO;
    }
    _incoming.emplace(st);
    if (S_ISDIR(st.st_mode) && self.action != SPMove && self.action != SPFolder) {
        _incomingContents = contentsRevision(item, ^BOOL {
            return !awaitTransfer(self.progress);
        });
        if (!_incomingContents) {
            if (error)
                *error = self.progress.cancelled
                             ? posixError(ECANCELED)
                             : failure(@"Couldn’t verify the completed folder. The original was kept.");
            return NO;
        }
    }
    return YES;
}
- (SPChange *)undoCreation:(SPNode *)node {
    SPChange *inverse = [SPChange action:SPTrash node:node to:nil];
    inverse.requiresEmpty = self.action == SPFolder || self.requiresEmpty;
    if (!inverse.requiresEmpty) {
        inverse.sourceRevision = fileRevision(node.url);
        if (!inverse.sourceRevision) return nil;
        if ((node.folder || node.package) && !self.restoreSource && !self.pairedCopy) {
            inverse.childrenRevision = _incomingContents ?: self.childrenRevision ?:
                contentsRevision(node.url, ^BOOL {return !awaitTransfer(self.progress);});
            if (!inverse.childrenRevision) return nil;
        }
    }
    struct stat current{};
    if (lstat(node.url.fileSystemRepresentation, &current) ||
        ![node.identity isEqual:identityFor(current.st_dev, current.st_ino, current.st_mode)] ||
        (_incoming && !_incoming->matches(current, true)))
        return nil;
    return inverse;
}
- (BOOL)checkComparedSource:(NSError **)error {
    if (self.action != SPCopy || !self.sourceRevision) return YES;
    if ([self.sourceRevision isEqual:fileRevision(self.source)] &&
        (!self.childrenRevision || [self.childrenRevision isEqual:contentsRevision(self.source, ^BOOL {
                                                              return !awaitTransfer(self.progress);
                                                          })]))
        return YES;
    if (error)
        *error = self.progress.cancelled
                     ? posixError(ECANCELED)
                     : failure(@"The source changed since comparison. Compare the folders again.");
    return NO;
}
- (BOOL)publish:(NSURL *)incoming from:(const StagingDirectory *)area error:(NSError **)error {
    NSURL *dest = self.destination;
    if (area && !area->current()) {
        if (error) *error = posixError(ESTALE);
        return NO;
    }
    if (![self recordIncoming:incoming error:error] || ![self checkComparedSource:error]) return NO;
    if (!awaitTransfer(self.progress)) {
        if (error) *error = posixError(ECANCELED);
        return NO;
    }
    auto ready = [&] {
        struct stat status{};
        return (!area || area->current()) &&
               [self.parentIdentity isEqual:directoryIdentity(dest.URLByDeletingLastPathComponent)] &&
               (!self.source || ([self.identity isEqual:fileIdentity(self.source)] &&
                                 [self.sourceParentIdentity
                                     isEqual:directoryIdentity(self.source.URLByDeletingLastPathComponent)])) &&
               (self.action != SPCopy || !self.sourceRevision ||
                [self.sourceRevision isEqual:fileRevision(self.source)]) &&
               !lstat(incoming.fileSystemRepresentation, &status) && _incoming->matches(status);
    };
    if (!ready()) {
        if (error) *error = failure(@"A location changed during the transfer. The original was kept.");
        return NO;
    }
    if (self.replaceRevision) {
        struct stat existing{}, staged{};
        if (lstat(dest.fileSystemRepresentation, &existing) || !S_ISREG(existing.st_mode) ||
            lstat(incoming.fileSystemRepresentation, &staged) || !S_ISREG(staged.st_mode) ||
            !canTrashOnDisk(dest) || ![self.replaceRevision isEqual:fileRevision(dest)] ||
            [self.identity isEqual:fileIdentity(dest)]) {
            if (error) *error = failure(@"The previous item changed. Review the conflict again.");
            return NO;
        }
        NSString *original = fileIdentity(dest);
        NSURL *backup = nil;
        if (![files() trashItemAtURL:dest resultingItemURL:&backup error:error]) return NO;
        SPNode *item = backup ? [SPNode read:backup] : nil;
        if (!item || ![original isEqual:item.identity]) {
            self.needsReview = YES;
            if (error)
                *error = failure(@"Couldn’t verify the previous item in Trash. The incoming item was kept at its "
                                 @"original location.");
            return NO;
        }
        self.restoreReplaced = [SPChange action:SPMove node:item to:dest];
        self.restoreReplaced.restoringTrash = YES;
    }
    if (self.restoreReplaced && !ready()) {
        if (error) *error = posixError(ESTALE);
    } else if (exclusiveMove(incoming, dest, error))
        return YES;
    if (self.restoreReplaced) {
        SPChange *restore = self.restoreReplaced;
        if (![restore.identity isEqual:fileIdentity(restore.source)] ||
            ![self.parentIdentity isEqual:directoryIdentity(dest.URLByDeletingLastPathComponent)] ||
            !exclusiveMove(restore.source, dest, nil)) {
            self.needsReview = YES;
            if (error)
                *error = failure(
                    [@"Couldn’t restore the previous item from " stringByAppendingString:restore.source.path]);
        }
        self.restoreReplaced = nil;
    }
    return NO;
}
- (BOOL)confirmDuplicate:(NSError **)error {
    NSURL *source = self.source, *keeper = self.keepURL;
    BOOL (^unchanged)() = ^BOOL {
        return [self.sourceRevision isEqual:fileRevision(source)] &&
               [self.keepRevision isEqual:fileRevision(keeper)] && ![self.identity isEqual:fileIdentity(keeper)] &&
               !hasResourceFork(source) && !hasResourceFork(keeper);
    };
    SPCancelled stopped = ^BOOL {
        return !awaitTransfer(self.progress);
    };
    if (unchanged() && equalContents(source, keeper, stopped, error) && unchanged() && !stopped()) return YES;
    if (error && !*error)
        *error = self.progress.cancelled
                     ? posixError(ECANCELED)
                     : failure(@"One of these copies changed. Scan again before moving anything to Trash.");
    return NO;
}

- (BOOL)changeAttribute:(NSError **)error {
    NSURL *url = [NSURL fileURLWithPath:self.source.path isDirectory:self.source.hasDirectoryPath];
    struct stat status{};
    if (!self.attributeValue || !self.expectedAttribute || lstat(url.fileSystemRepresentation, &status) ||
        (!S_ISDIR(status.st_mode) && !S_ISREG(status.st_mode)) ||
        ![self.identity isEqual:identityFor(status.st_dev, status.st_ino, status.st_mode)]) {
        if (error) *error = failure(@"Only a verified file or folder can be edited.");
        return NO;
    }
    BOOL permissions = [self.attribute isEqual:NSFilePosixPermissions];
    BOOL locked = [self.attribute isEqual:NSFileImmutable];
    BOOL extension = [self.attribute isEqual:NSFileExtensionHidden];
    if ((!permissions && !locked && !extension) ||
        (permissions && (self.attributeValue.unsignedIntegerValue > 0777 || status.st_uid != geteuid() ||
                         (status.st_mode & (S_ISUID | S_ISGID))))) {
        if (error) *error = failure(@"This property can’t be changed here.");
        return NO;
    }
    NSNumber *old = nil;
    if (permissions)
        old = @(status.st_mode & 0777);
    else if (![url getResourceValue:&old
                             forKey:locked ? NSURLIsUserImmutableKey : NSURLHasHiddenExtensionKey
                              error:error])
        return NO;
    if (![old isEqual:self.expectedAttribute]) {
        if (error) *error = failure(@"This setting changed. Get Info again to see the current value.");
        return NO;
    }
    if (!permissions)
        return [url setResourceValue:self.attributeValue
                              forKey:locked ? NSURLIsUserImmutableKey : NSURLHasHiddenExtensionKey
                               error:error];
    int fd = open(url.fileSystemRepresentation, O_NOFOLLOW | O_CLOEXEC | O_EVTONLY);
    if (fd < 0) {
        if (error) *error = posixError(errno);
        return NO;
    }
    struct stat opened{};
    BOOL verified = fstat(fd, &opened) == 0 && sameVersion(status, opened);
    BOOL ok = verified && fchmod(fd, (opened.st_mode & 07000) | self.attributeValue.unsignedShortValue) == 0;
    if (!ok && error)
        *error = verified ? posixError(errno) : failure(@"The item changed while permissions were being edited.");
    close(fd);
    return ok;
}

- (BOOL)apply:(NSError **)error result:(NSURL **)result {
    NSURL *src = self.source, *dest = self.destination;
    SPAction action = self.action;
    if ((!src && action != SPFolder && action != SPFile) ||
        (!dest && action != SPTags && action != SPAttribute && action != SPTrash)) {
        if (error) *error = failure(@"Missing source or destination.");
        return NO;
    }
    if (src && (![self.identity isEqual:fileIdentity(src)] ||
                ![self.sourceParentIdentity isEqual:directoryIdentity(src.URLByDeletingLastPathComponent)])) {
        if (error) *error = failure(@"The original item or its folder changed. Refresh and try again.");
        return NO;
    }
    if (![self checkComparedSource:error]) return NO;
    if (self.restoringTrash && self.sourceRevision && ![self.sourceRevision isEqual:fileRevision(src)]) {
        if (error) *error = failure(@"The item in Trash changed. It was left in place.");
        return NO;
    }
    if (action == SPTrash && !canTrashOnDisk(src)) {
        if (error) *error = failure(@"This item is protected or already in Trash.");
        return NO;
    }
    if ((action == SPMove || action == SPAttribute) && !canRelocateOnDisk(src)) {
        if (error) *error = failure(@"This location is protected and can’t be changed here.");
        return NO;
    }
    if (action == SPTags) {
        struct stat item{};
        if (lstat(src.fileSystemRepresentation, &item) || S_ISLNK(item.st_mode)) {
            if (error) *error = failure(@"Select the original item to change its tags.");
            return NO;
        }
    }
    if (!awaitTransfer(self.progress)) {
        if (error) *error = posixError(ECANCELED);
        return NO;
    }
    NSString *occupied = fileIdentity(dest);
    BOOL replacing = self.replaceRevision && (action == SPCopy || action == SPMove) &&
                     ![occupied isEqual:self.identity] && [self.replaceRevision isEqual:fileRevision(dest)];
    if (replacing && !canTrashOnDisk(dest)) {
        if (error) *error = failure(@"This location can’t be replaced.");
        return NO;
    }
    BOOL caseOnly = action == SPMove && occupied && [occupied isEqual:self.identity] &&
                    [src.URLByDeletingLastPathComponent.path isEqual:dest.URLByDeletingLastPathComponent.path] &&
                    ![leaf(src) isEqual:leaf(dest)] &&
                    [leaf(src) caseInsensitiveCompare:leaf(dest)] == NSOrderedSame;
    if (dest && (![self.parentIdentity isEqual:directoryIdentity(dest.URLByDeletingLastPathComponent)] ||
                 !validName(leaf(dest)) || (occupied && !caseOnly && !replacing))) {
        if (error) *error = failure(@"The destination folder changed or the name is already taken.");
        return NO;
    }
    if (src && dest && (self.action == SPCopy || self.action == SPMove)) {
        if (replacing && [[src.URLByResolvingSymlinksInPath path]
                             hasPrefix:[dest.URLByResolvingSymlinksInPath.path stringByAppendingString:@"/"]]) {
            if (error) *error = failure(@"The destination contains the source.");
            return NO;
        }
        if (!outsideFolder(src, dest.URLByDeletingLastPathComponent)) {
            if (error) *error = failure(@"Choose a verified destination outside the source folder.");
            return NO;
        }
    }
    *result = dest;
    switch (action) {
    case SPFolder:
    case SPFile:
    case SPLink: {
        StagingDirectory area(dest, error, true);
        if (!area.url()) return NO;
        NSURL *item = childURL(area.url(), @"new");
        BOOL created = action == SPFolder ? [files() createDirectoryAtURL:item
                                                withIntermediateDirectories:NO
                                                                 attributes:nil
                                                                      error:error]
                       : action == SPLink
                           ? [files() createSymbolicLinkAtURL:item withDestinationURL:src error:error]
                           : [[NSData data] writeToURL:item options:NSDataWritingWithoutOverwriting error:error];
        return created && [self publish:item from:&area error:error];
    }
    case SPCopy:
        return [self copyOnTargetVolume:NO error:error];
    case SPMove: {
        if (caseOnly) return changeCase(src, dest, self.identity, error);
        struct stat origin{}, target{};
        if (lstat(src.fileSystemRepresentation, &origin) ||
            stat(dest.URLByDeletingLastPathComponent.fileSystemRepresentation, &target)) {
            if (error) *error = posixError(errno);
            return NO;
        }
        if (origin.st_dev != target.st_dev) return [self copyOnTargetVolume:YES error:error];
        return [self publish:src from:nullptr error:error];
    }
    case SPAlias: {
        NSData *bookmark = [src bookmarkDataWithOptions:NSURLBookmarkCreationSuitableForBookmarkFile
                         includingResourceValuesForKeys:nil
                                          relativeToURL:nil
                                                  error:error];
        if (!bookmark) return NO;
        StagingDirectory stage(dest, error);
        if (!stage.url()) return NO;
        NSURL *alias = childURL(stage.url(), @"alias");
        return [NSURL writeBookmarkData:bookmark toURL:alias options:0 error:error] && [self publish:alias
                                                                                                from:&stage
                                                                                               error:error];
    }
    case SPTrash:
        // Undo and redo first restore a cross-volume original. Verify the
        // restored contents before moving the other tree, including nested edits.
        if (self.pairedCopy) {
            SPCopyVerification *check = [SPCopyVerification new];
            SPCancelled cancelled = ^BOOL {
                return !awaitTransfer(self.progress);
            };
            if (![check check:self.pairedCopy against:src trackChanges:YES cancelled:cancelled error:nil] ||
                ![check unchangedAt:src cancelled:cancelled]) {
                self.needsReview = !cancelled();
                if (error)
                    *error = self.needsReview ? failure(@"The two copies no longer match. Both locations were "
                                                        @"kept. Review them before continuing.")
                                              : posixError(ECANCELED);
                return NO;
            }
        }
        if (self.sourceRevision && ![self.sourceRevision isEqual:fileRevision(src)]) {
            if (error) *error = failure(@"The file changed since the operation. The item was kept.");
            return NO;
        }
        if ((self.requiresEmpty && !emptyDirectory(src)) ||
            (self.childrenRevision && ![self.childrenRevision isEqual:contentsRevision(src, ^BOOL {
                                                                  return !awaitTransfer(self.progress);
                                                              })])) {
            if (error)
                *error = self.progress.cancelled ? posixError(ECANCELED)
                                                 : failure(@"The folder’s contents changed or couldn’t be "
                                                           @"checked. Nothing in it was moved to Trash.");
            return NO;
        }
        if (self.keepURL && ![self confirmDuplicate:error]) return NO;
        if (!awaitTransfer(self.progress) || ![self.identity isEqual:fileIdentity(src)] ||
            ![self.sourceParentIdentity isEqual:directoryIdentity(src.URLByDeletingLastPathComponent)] ||
            (self.sourceRevision && ![self.sourceRevision isEqual:fileRevision(src)])) {
            if (error) *error = posixError(self.progress.cancelled ? ECANCELED : ESTALE);
            return NO;
        }
        return [files() trashItemAtURL:src resultingItemURL:result error:error];
    case SPArchive:
    case SPExtract:
        return [self processArchive:error];
    case SPExport:
        return [self.document writeForChange:self error:error];
    case SPAttribute:
        *result = src;
        return [self changeAttribute:error];
    case SPTags:
        *result = src;
        return [src setResourceValue:self.tags forKey:NSURLTagNamesKey error:error];
    }
}
- (SPChange *)perform:(NSError **)error {
    self.warning = nil;
    self.needsReview = NO;
    self.copiedInsteadOfMoved = NO;
    self.restoreReplaced = nil;
    self.restoreSource = nil;
    self.output = nil;
    _incoming.reset();
    _incomingContents = nil;
    if (!(self.source ?: self.destination).isFileURL || (self.destination && !self.destination.isFileURL)) {
        if (error) *error = failure(@"Choose an item on a mounted volume.");
        return nil;
    }
    __block NSError *problem = nil;
    __block NSURL *output = nil;
    __block NSArray *previous = nil;
    __block BOOL ok = NO;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    void (^run)(NSURL *) = ^(NSURL *url) {
        if (![url.path isEqual:(self.source ?: self.destination).path]) {
            problem = failure(@"The location changed during the operation.");
            return;
        }
        if (self.action == SPTags) {
            NSURL *fresh = [NSURL fileURLWithPath:url.path isDirectory:NO];
            if (![fresh getResourceValue:&previous forKey:NSURLTagNamesKey error:&problem]) return;
            if (self.expectedTags &&
                ![[NSSet setWithArray:self.expectedTags] isEqual:[NSSet setWithArray:previous ?: @[]]]) {
                problem = failure(@"The tags changed. Review the current tags and try again.");
                return;
            }
            if (self.addTag || self.removeTag) {
                NSMutableOrderedSet *updated = [NSMutableOrderedSet orderedSetWithArray:previous ?: @[]];
                if (self.addTag) [updated addObject:self.addTag];
                if (self.removeTag) [updated removeObject:self.removeTag];
                self.tags = updated.array;
            }
        }
        ok = [self apply:&problem result:&output];
    };
    NSError *coordinationError = nil;
    if (self.action == SPTrash && self.keepURL) {
        [coordinator coordinateReadingItemAtURL:self.keepURL
                                        options:NSFileCoordinatorReadingWithoutChanges
                               writingItemAtURL:self.source
                                        options:NSFileCoordinatorWritingForDeleting
                                          error:&coordinationError
                                     byAccessor:^(NSURL *keeper, NSURL *source) {
                                         if ([keeper.path isEqual:self.keepURL.path]) run(source);
                                     }];
    } else if (self.source && self.destination && self.action == SPMove &&
               [self.source.path caseInsensitiveCompare:self.destination.path] == NSOrderedSame) {
        [coordinator coordinateWritingItemAtURL:self.source
                                        options:NSFileCoordinatorWritingForMoving
                                          error:&coordinationError
                                     byAccessor:^(NSURL *source) {
                                         run(source);
                                         if (ok) [coordinator itemAtURL:source didMoveToURL:self.destination];
                                     }];
    } else if (self.source && self.destination && self.action == SPMove) {
        [coordinator coordinateWritingItemAtURL:self.source
                                        options:NSFileCoordinatorWritingForMoving
                               writingItemAtURL:self.destination
                                        options:0
                                          error:&coordinationError
                                     byAccessor:^(NSURL *src, NSURL *dest) {
                                         if ([dest.path isEqual:self.destination.path]) {
                                             run(src);
                                             if (ok && !self.copiedInsteadOfMoved)
                                                 [coordinator itemAtURL:src didMoveToURL:dest];
                                         }
                                     }];
    } else if (self.source && self.destination) {
        [coordinator coordinateReadingItemAtURL:self.source
                                        options:NSFileCoordinatorReadingWithoutChanges
                               writingItemAtURL:self.destination
                                        options:0
                                          error:&coordinationError
                                     byAccessor:^(NSURL *src, NSURL *dest) {
                                         if ([dest.path isEqual:self.destination.path]) run(src);
                                     }];
    } else {
        [coordinator coordinateWritingItemAtURL:self.source ?: self.destination
                                        options:self.action == SPTrash ? NSFileCoordinatorWritingForDeleting : 0
                                          error:&coordinationError
                                     byAccessor:run];
    }
    if (!ok) {
        if (error) *error = coordinationError ?: problem ?: failure(@"The operation couldn’t be completed.");
        return nil;
    }
    BOOL moved = self.action == SPTrash || (self.action == SPMove && !self.copiedInsteadOfMoved &&
                                            !self.restoreSource && !self.restoringTrash);
    SPNode *node = output ? [SPNode read:output] : nil;
    if (!node || ((self.action == SPTrash || self.action == SPTags || self.action == SPAttribute) &&
                  ![node.identity isEqual:self.identity]))
        return nil;
    if (self.action == SPMove && ![node.identity isEqual:self.identity]) {
        struct stat restored{}, parent{};
        if (lstat(output.fileSystemRepresentation, &restored) ||
            stat(self.source.URLByDeletingLastPathComponent.fileSystemRepresentation, &parent) ||
            parent.st_dev == restored.st_dev)
            return nil;
    }
    self.output = node;
    SPChange *inverse = moved || self.action == SPAttribute || self.action == SPTags
                            ? [SPChange action:moved ? SPMove : self.action node:node to:moved ? self.source : nil]
                            : [self undoCreation:node];
    if (!inverse) return nil;
    if (moved) inverse.parentIdentity = self.sourceParentIdentity;
    if (self.action == SPTrash) {
        inverse.restoringTrash = YES;
        inverse.sourceRevision = fileRevision(node.url);
        inverse.requiresEmpty = self.requiresEmpty;
        inverse.childrenRevision = self.childrenRevision;
    }
    if (self.action == SPTrash || self.restoringTrash) {
        inverse.keepURL = self.keepURL;
        inverse.keepRevision = self.keepRevision;
    }
    inverse.pairedCopy = self.restoreSource ? self.source : self.pairedCopy;
    if (self.action == SPAttribute) {
        inverse.attribute = self.attribute;
        inverse.expectedAttribute = self.attributeValue;
        inverse.attributeValue = self.expectedAttribute;
    }
    if (self.action == SPTags) {
        inverse.tags = previous ?: @[];
        inverse.expectedTags = self.tags;
    }
    return inverse;
}
@end
