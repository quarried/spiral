#import "browser/workspace.hpp"
#import "storage/analyzer.hpp"
#import "browser/info.hpp"
#import "browser/linked.hpp"
#import "network/sftp_view.hpp"

namespace {
// Look up complete path components. Renaming Design must leave Design Archive alone.
struct Moves {
    NSMutableDictionary<NSString *, SPChange *> *bySource = [NSMutableDictionary new];

    SPChange *containing(NSString *path) const {
        if (!bySource.count) return nil;
        while (path.length > 1) {
            SPChange *move = bySource[path];
            if (move) return move;
            path = path.stringByDeletingLastPathComponent;
        }
        return nil;
    }

    NSString *updated(NSString *path) const {
        SPChange *move = containing(path);
        if (!move || move.action == SPTrash || !move.output) return path;
        NSUInteger prefix = move.source.path.length;
        if (prefix == path.length) return move.output.url.path;
        return [move.output.url.path stringByAppendingPathComponent:[path substringFromIndex:prefix + 1]];
    }

    NSDictionary *state(NSDictionary *before) const {
        NSMutableDictionary *after = before.mutableCopy;
        after[@"path"] = updated(before[@"path"]);
        if (before[@"viewport"][@"path"]) {
            NSMutableDictionary *viewport = [before[@"viewport"] mutableCopy];
            viewport[@"path"] = updated(viewport[@"path"]);
            after[@"viewport"] = viewport;
        }
        if (before[@"selected"]) {
            NSMutableArray *paths = [NSMutableArray new];
            for (NSString *path in before[@"selected"]) [paths addObject:updated(path)];
            after[@"selected"] = paths;
        }
        return after;
    }

    void updateHistory(NSMutableArray<NSDictionary *> *history) const {
        for (NSUInteger i = 0; i < history.count; ++i) {
            NSDictionary *entry = history[i];
            if (containing(entry[@"path"])) history[i] = state(entry);
        }
    }

    void updatePreferences() const {
        NSUserDefaults *defaults = prefs();
        NSArray *favorites = [defaults arrayForKey:@"Favorites"];
        NSMutableOrderedSet *updatedFavorites = [NSMutableOrderedSet new];
        for (NSString *path in favorites) [updatedFavorites addObject:updated(path)];
        if (favorites && ![updatedFavorites.array isEqual:favorites])
            [defaults setObject:updatedFavorites.array forKey:@"Favorites"];

        for (NSString *key in @[ @"FavoriteNames", @"FolderViews" ]) {
            NSDictionary *original = [defaults dictionaryForKey:key];
            NSMutableDictionary *result = original.mutableCopy;
            for (NSString *path in original) {
                NSString *next = updated(path);
                if ([next isEqual:path]) continue;
                [result removeObjectForKey:path];
                result[next] = original[path];
            }
            if (original && ![original isEqual:result]) [defaults setObject:result forKey:key];
        }
        NSArray *searches = [defaults arrayForKey:@"Searches"];
        NSMutableArray *next = searches.mutableCopy;
        updateHistory(next);
        if (searches && ![searches isEqual:next]) [defaults setObject:next forKey:@"Searches"];
    }
};
}

@implementation SPApplication (Reconciliation)
- (void)updateShelf:(const Moves &)moves {
    NSMutableArray *shelf = [NSMutableArray new];
    NSMutableArray<SPNode *> *pending = [NSMutableArray new];
    for (SPNode *item in self.shelf) {
        SPChange *move = moves.containing(item.url.path);
        if (!move)
            [shelf addObject:item];
        else if (move.action == SPMove && move.output) {
            if ([move.source.path isEqual:item.url.path]) {
                if ([move.identity isEqual:item.identity]) [shelf addObject:move.output];
            } else {
                // A move across disks gives every child a new identity. Keep its new
                // path visible but unavailable for transfers until it has been read.
                SPNode *reference = [SPNode new];
                reference.url = [NSURL fileURLWithPath:moves.updated(item.url.path) isDirectory:item.folder];
                reference.name = item.name;
                [shelf addObject:reference];
                [pending addObject:reference];
            }
        }
    }
    self.shelf = shelf;
    [self refreshShelf];
    if (!pending.count) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMapTable *loaded = [NSMapTable strongToStrongObjectsMapTable];
        for (SPNode *reference in pending) {
            @autoreleasepool {
                SPNode *item = [SPNode read:reference.url];
                if (item) [loaded setObject:item forKey:reference];
            }
        }
        // A second transfer or a user edit may have changed the shelf while we read.
        dispatch_async(dispatch_get_main_queue(), ^{
            for (NSUInteger i = 0; i < self.shelf.count; ++i) {
                SPNode *current = [loaded objectForKey:self.shelf[i]];
                if (current) self.shelf[i] = current;
            }
            [self refreshShelf];
        });
    });
}

- (void)updateClipboard:(const Moves &)moves {
    NSPasteboard *board = self.fileBoard;
    if (!self.clipboard.count || self.cutCount != board.changeCount) return;
    NSMutableArray *remaining = [NSMutableArray new];
    for (SPNode *node in self.clipboard)
        if (!moves.containing(node.url.path)) [remaining addObject:node];
    if (remaining.count == self.clipboard.count) return;
    self.clipboard = remaining.count ? remaining : nil;
    [board clearContents];
    if (remaining.count)
        [board writeObjects:[remaining valueForKey:@"url"]];
    else
        self.cut = NO;
    self.cutCount = board.changeCount;
}

- (void)reconcile:(NSArray<SPChange *> *)changes owner:(SPWorkspace *)owner {
    refreshServerWindows(changes);
    [self applyChanges:changes owner:owner refreshAnalyzer:YES];
}

- (void)reconcileBrowser:(NSArray<SPChange *> *)changes owner:(SPWorkspace *)owner {
    [self applyChanges:changes owner:owner refreshAnalyzer:NO];
}

- (void)applyChanges:(NSArray<SPChange *> *)changes owner:(SPWorkspace *)owner refreshAnalyzer:(BOOL)refresh {
    [self refreshInformation:changes];
    Moves moves;
    NSMutableDictionary<NSString *, NSMutableArray *> *destinations = [NSMutableDictionary new];
    NSMutableSet *parents = [NSMutableSet new];
    for (SPChange *change in changes) {
        if (change.destination) {
            NSString *parent = change.destination.URLByDeletingLastPathComponent.path;
            if (!destinations[parent]) destinations[parent] = [NSMutableArray new];
            [destinations[parent] addObject:change.destination.path];
            [parents addObject:parent];
        }
        if ((change.action == SPTrash || change.action == SPMove) && !change.copiedInsteadOfMoved) {
            moves.bySource[change.source.path] = change;
            [parents addObject:change.source.URLByDeletingLastPathComponent.path];
            if (change.action == SPTrash && change.output)
                [parents addObject:change.output.url.URLByDeletingLastPathComponent.path];
        } else if (change.action == SPTags || change.action == SPAttribute) {
            [parents addObject:change.source.URLByDeletingLastPathComponent.path];
        }
    }
    if (!parents.count) return;
    if (moves.bySource.count) {
        moves.updatePreferences();
        [self updateShelf:moves];
        [self updateClipboard:moves];
    }
    for (SPWorkspace *host in self.windows) {
        if (moves.bySource.count) {
            if (host.closedPane) host.closedPane = moves.state(host.closedPane);
            if (host.linked) {
                NSArray *roots = host.linked.roots;
                host.linked.roots = @[ moves.updated(roots[0]), moves.updated(roots[1]) ];
            }
            [host reloadPlaces];
        }
        for (SPPane *pane in host.right ? @[ host.left, host.right ] : @[ host.left ]) {
            if (moves.bySource.count) {
                moves.updateHistory(pane.past);
                moves.updateHistory(pane.future);
            }
            SPChange *move = moves.containing(pane.url.path);
            if (move.action == SPTrash) {
                [pane go:move.source.URLByDeletingLastPathComponent];
                continue;
            }
            if (move.output) {
                [pane restore:moves.state(pane.state)];
                continue;
            }
            if (![pane displaysChangesIn:parents]) continue;
            if (host == owner && destinations[pane.url.path]) pane.pendingSelection = destinations[pane.url.path];
            [pane reload];
        }
    }

    if (!refresh) return;
    SPAnalyzer *analyzer = self.analyzer;
    NSString *root = analyzer.rootURL.path;
    if (!analyzer.window.visible || !root) return;
    NSString *relocated = moves.updated(root);
    if (![relocated isEqual:root]) {
        [analyzer start:directoryURL(relocated)];
        return;
    }
    NSString *prefix = [root isEqual:@"/"] ? root : [root stringByAppendingString:@"/"];
    BOOL startup = [root isEqual:@"/System/Volumes/Data"];
    if (moves.containing(root)) return [analyzer refresh:nil];
    NSMutableSet *affected = [NSMutableSet new];
    for (NSString *parent in parents) {
        if ([parent hasPrefix:prefix] || [parent isEqual:root])
            [affected addObject:parent];
        else if (startup && ![parent hasPrefix:@"/Volumes/"])
            [affected addObject:[root stringByAppendingPathComponent:parent]];
    }
    if (affected.count) [analyzer refreshFolders:affected];
}
@end
