#import "files/plan.hpp"

@implementation SPIncoming
- (SPChange *)chosenChange {
    switch (self.decision) {
    case SPKeepBoth:
        return self.keep;
    case SPSkipItem:
        return nil;
    case SPReplaceItem:
        return self.replace;
    }
}
@end

static BOOL addToPlan(NSMutableArray<SPIncoming *> *plan, NSArray<SPNode *> *items, NSURL *destination, BOOL move,
                      BOOL merge, NSMutableSet *visited, NSString *__strong *problem) {
    NSString *parentID = directoryIdentity(destination);
    if (!parentID) {
        *problem = [@"The destination is unavailable. " stringByAppendingString:destination.path];
        return NO;
    }
    NSMutableSet *reserved = [NSMutableSet new], *replacementNames = [NSMutableSet new];
    for (SPNode *node in items) {
        @autoreleasepool {
            if (move && (node.mount || !canRelocate(node.url))) {
                *problem = [@"This location can’t be moved. " stringByAppendingString:node.url.path];
                return NO;
            }
            if (move && [node.url.URLByDeletingLastPathComponent.path isEqual:destination.path]) continue;
            if (!node.identity || ![node.identity isEqual:fileIdentity(node.url)]) {
                *problem = [@"The source changed. " stringByAppendingString:node.url.path];
                return NO;
            }
            if (node.folder || node.package) {
                if (!outsideFolder(node.url, destination)) {
                    *problem = @"A folder can’t go inside itself.";
                    return NO;
                }
            }
            NSString *newName = nextName(destination, node.name, reserved);
            if (!validName(newName)) {
                *problem = [@"Choose a shorter name for " stringByAppendingString:node.name];
                return NO;
            }
            SPIncoming *entry = [SPIncoming new];
            entry.item = node;
            entry.keep = [SPChange action:move ? SPMove : SPCopy node:node to:childURL(destination, newName)];
            entry.keep.parentIdentity = parentID;
            entry.conflict = ![newName isEqual:node.name];
            if (entry.conflict) {
                NSURL *dest = childURL(destination, node.name);
                NSString *revision = fileRevision(dest);
                entry.existing = revision ? [SPNode read:dest] : nil;
                NSString *key = node.name.precomposedStringWithCanonicalMapping.lowercaseString;
                if (entry.existing && ![entry.existing.identity isEqual:node.identity] &&
                    ![replacementNames containsObject:key] && !entry.existing.mount &&
                    canRelocate(entry.existing.url)) {
                    [replacementNames addObject:key];
                    entry.mergeable = !move && node.folder && entry.existing.folder;
                    if (merge && entry.mergeable) {
                        if ([visited containsObject:node.identity]) {
                            *problem = @"A folder was encountered twice. The merge was stopped.";
                            return NO;
                        }
                        [visited addObject:node.identity];
                        SPListing *children = [SPListing new];
                        [children load:node.url
                                   query:@""
                               recursive:NO
                                  hidden:YES
                                    sort:nil
                            foldersFirst:NO
                               cancelled:^BOOL {
                                   return NO;
                               }];
                        if (children.problem || children.skipped) {
                            *problem =
                                children.problem
                                    ?: [@"Couldn’t read every item in " stringByAppendingString:node.url.path];
                            return NO;
                        }
                        if (!addToPlan(plan, children.items, entry.existing.url, NO, YES, visited, problem))
                            return NO;
                        continue;
                    }
                    // A replacement never removes a folder tree or follows a symlink.
                    if (!node.folder && !node.package && !entry.existing.folder && !entry.existing.package &&
                        !entry.existing.link && !node.link) {
                        entry.replace = [SPChange action:move ? SPMove : SPCopy node:node to:dest];
                        entry.replace.replaceRevision = revision;
                        entry.replace.parentIdentity = parentID;
                    }
                }
            }
            [plan addObject:entry];
        }
    }
    return YES;
}
NSArray<SPIncoming *> *planTransfer(NSArray<SPNode *> *items, NSURL *destination, BOOL move, BOOL merge,
                                    NSString **problem) {
    NSMutableArray *plan = [NSMutableArray new];
    NSString *message = nil;
    if (!addToPlan(plan, topLevelItems(items), destination, move, merge, [NSMutableSet new], &message)) {
        if (problem) *problem = message;
        return nil;
    }
    return plan;
}

NSArray<SPChange *> *planGroup(NSArray<SPNode *> *items, NSURL *folder, NSString **problem) {
    if (fileIdentity(folder) || !validName(leaf(folder))) {
        if (problem) *problem = @"Choose an unused folder name.";
        return nil;
    }
    NSMutableArray *changes = [NSMutableArray arrayWithObject:[SPChange action:SPFolder node:nil to:folder]];
    NSMutableSet *reserved = [NSMutableSet new];
    NSURL *parent = directoryURL(folder.path);
    for (SPNode *item in topLevelItems(items)) {
        NSString *name = nextName(nil, item.name, reserved);
        if (!validName(name)) {
            if (problem) *problem = [@"Choose a shorter name for " stringByAppendingString:item.name];
            return nil;
        }
        [changes addObject:[SPChange action:SPMove node:item to:childURL(parent, name)]];
    }
    return changes;
}

NSArray<SPChange *> *planDuplicates(NSArray<SPNode *> *items, SPAction action, NSString **problem) {
    NSMutableDictionary<NSString *, NSMutableSet *> *reserved = [NSMutableDictionary new];
    NSMutableArray *changes = [NSMutableArray new];
    NSString *suffix = action == SPLink ? @" link" : action == SPAlias ? @" alias" : @"";
    for (SPNode *item in items) {
        NSURL *parent = item.url.URLByDeletingLastPathComponent;
        if (!reserved[parent.path]) reserved[parent.path] = [NSMutableSet new];
        NSString *name = nextName(parent, [item.name stringByAppendingString:suffix], reserved[parent.path]);
        if (!validName(name)) {
            if (problem) *problem = [@"Choose a shorter name for " stringByAppendingString:item.name];
            return nil;
        }
        [changes addObject:[SPChange action:action node:item to:childURL(parent, name)]];
    }
    return changes;
}
