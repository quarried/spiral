#import "files/batches.hpp"
#import "files/document.hpp"
#import "network/sftp.hpp"

enum class Direction { Forward, Undo, Redo };

@interface SPHistoryStep ()
@property Direction direction;
@end

@implementation SPHistoryStep
+ (instancetype)step:(NSArray<SPChange *> *)changes title:(NSString *)title {
    SPHistoryStep *step = [SPHistoryStep new];
    step->_changes = changes.copy;
    step->_title = title.copy;
    return step;
}

- (SPHistoryStep *)remainingAfter:(NSUInteger)completed {
    if (completed >= _changes.count) return nil;
    NSRange range = NSMakeRange(completed, _changes.count - completed);
    SPHistoryStep *rest = [SPHistoryStep step:[_changes subarrayWithRange:range] title:_title];
    rest.direction = self.direction;
    return rest;
}
- (BOOL)usesVolume:(NSString *)path {
    NSString *prefix = [path stringByAppendingString:@"/"];
    auto includes = [&](NSURL *url) { return [url.path isEqual:path] || [url.path hasPrefix:prefix]; };
    for (SPChange *change in self.changes) {
        if (includes(change.source) || includes(change.destination) || includes(change.keepURL) ||
            includes(change.pairedCopy))
            return YES;
        for (SPNode *item in change.archiveItems)
            if (includes(item.url)) return YES;
        for (SPNode *item in change.document.inputs)
            if (includes(item.url)) return YES;
    }
    return NO;
}
@end

@interface SPBatch ()
@property SPHistoryStep *step;
@property(copy) SPBatchCompletion completion;
@end

@implementation SPBatch
- (instancetype)initWithStep:(SPHistoryStep *)step completion:(SPBatchCompletion)completion {
    if (!(self = [super init])) return nil;
    _step = step;
    _title = step.title;
    _total = step.changes.count;
    SPChange *first = step.changes.firstObject;
    _file = (first.source ?: first.destination).path;
    _progress = [NSProgress discreteProgressWithTotalUnitCount:_total * 1000];
    _progress.cancellable = YES;
    _progress.pausable = YES;
    _completion = [completion copy];
    return self;
}

- (void)finish:(NSUInteger)completed problems:(NSArray<NSString *> *)problems {
    _completed = completed;
    _ended = YES;
    _bytes = _expected = 0;
    NSMutableArray *trashed = nil;
    for (NSUInteger i = 0; i < completed; ++i) {
        SPChange *change = _step.changes[i];
        if (change.action == SPTrash && change.output && !change.pairedCopy) {
            if (!trashed) trashed = [NSMutableArray new];
            [trashed addObject:change.output];
        }
    }
    _trashed = trashed.copy;
    if (problems.count) _problem = [problems componentsJoinedByString:@"\n"];
    SPChange *stopped = completed < _step.changes.count ? _step.changes[completed] : nil;
    if (stopped.needsReview) _review = stopped;
    if (_step.direction == Direction::Forward) _retry = [_step remainingAfter:completed + (_review ? 1 : 0)];
    _step = nil;
}

- (void)report:(NSString *)path
     completed:(NSUInteger)count
         bytes:(uint64_t)bytes
      expected:(uint64_t)expected
       changed:(dispatch_block_t)changed {
    double fraction = expected ? MIN(double(bytes) / expected, .99) : 0;
    _progress.completedUnitCount = count * 1000 + int64_t(fraction * 1000);
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_completed = count;
        self->_file = path;
        self->_bytes = bytes;
        self->_expected = expected;
        if (changed) changed();
    });
}

- (void)runVerifying:(BOOL)verify
             changed:(dispatch_block_t)changed
            finished:(void (^)(NSArray<SPChange *> *))finished {
    NSMutableArray<SPChange *> *reverse = [NSMutableArray new];
    NSMutableArray<NSString *> *problems = [NSMutableArray new];
    NSMutableDictionary<NSString *, NSString *> *created = [NSMutableDictionary new];
    NSMutableSet<SPSFTP *> *sessions = nil;
    NSUInteger completed = 0, unverified = 0;
    for (SPChange *change in _step.changes) {
        @autoreleasepool {
            if (!awaitTransfer(_progress)) break;
            if ([change isKindOfClass:SPServerTransfer.class]) {
                SPSFTP *session = ((SPServerTransfer *)change).session;
                if (!sessions) sessions = [NSMutableSet new];
                if (session) [sessions addObject:session];
            }
            NSString *parent = change.destination.URLByDeletingLastPathComponent.path;
            if (parent && !change.parentIdentity) change.parentIdentity = created[parent];
            change.progress = _progress;
            change.verify = verify || (change.action == SPCopy && change.destination &&
                                       (change.sourceRevision || change.replaceRevision));
            change.report = ^(NSString *path, uint64_t bytes, uint64_t total) {
                [self report:path completed:completed bytes:bytes expected:total changed:changed];
            };
            NSError *error = nil;
            SPChange *inverse = [change perform:&error];
            change.report = nil;
            change.progress = nil;
            NSString *path = (change.source ?: change.destination).path;
            if (error) {
                if (!_progress.cancelled || error.code != ECANCELED || ![error.domain isEqual:NSPOSIXErrorDomain])
                    [problems insertObject:[NSString stringWithFormat:@"%@\n%@", path, error.localizedDescription]
                                   atIndex:0];
                break;
            }
            if (change.action == SPFolder && inverse.identity) created[change.destination.path] = inverse.identity;
            if (inverse) {
                if (change.restoreReplaced) [reverse addObject:change.restoreReplaced];
                [reverse addObject:inverse];
                if (change.restoreSource) [reverse addObject:change.restoreSource];
            } else if (change.expectsUndo) {
                ++unverified;
            }
            if (change.warning) [problems addObject:change.warning];
            ++completed;
            if (completed % 16 == 0 || _total <= 16 || completed == _total)
                [self report:path completed:completed bytes:0 expected:0 changed:changed];
        }
    }
    // Retry history can outlive the window. Keep the plan, close the transport.
    for (SPSFTP *session in sessions) [session disconnect];
    // A retry may start after the batch created its destination folders.
    // Preserve those identities so a replacement at the same path stays untouched.
    if (created.count && completed < _step.changes.count) {
        for (NSUInteger i = completed; i < _step.changes.count; ++i) {
            SPChange *item = _step.changes[i];
            NSString *parent = item.destination.URLByDeletingLastPathComponent.path;
            if (parent && !item.parentIdentity) item.parentIdentity = created[parent];
        }
    }
    if (unverified)
        [problems addObject:[NSString stringWithFormat:@"Undo unavailable for %lu unverified items.",
                                                       (unsigned long)unverified]];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self finish:completed problems:problems];
        finished(reverse.reverseObjectEnumerator.allObjects);
    });
}
@end

@implementation SPTransferQueue {
    dispatch_queue_t _worker;
    NSMutableArray<SPBatch *> *_pending, *_history;
    NSMutableArray<SPHistoryStep *> *_undoSteps, *_redoSteps;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _worker = dispatch_queue_create(
        "io.spiral.transfers",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    _pending = [NSMutableArray new];
    _history = [NSMutableArray new];
    _undoSteps = [NSMutableArray new];
    _redoSteps = [NSMutableArray new];
    return self;
}

- (NSArray *)pending {
    return _pending.copy;
}
- (BOOL)usesVolume:(NSString *)path {
    if ([_current.step usesVolume:path]) return YES;
    for (SPBatch *batch in _pending)
        if ([batch.step usesVolume:path]) return YES;
    return NO;
}
- (NSArray *)history {
    return _history.copy;
}
- (SPHistoryStep *)undo {
    return _undoSteps.lastObject;
}
- (SPHistoryStep *)redo {
    return _redoSteps.lastObject;
}
- (NSUInteger)undoCount {
    return _undoSteps.count;
}

// Use only verified Trash receipts still owned by this session. A name alone
// is never enough to infer an original location.
- (NSArray<SPChange *> *)restoresFor:(NSArray<SPNode *> *)items requireAll:(BOOL)all {
    if (_current || !items.count || !isTrashLocation(items.firstObject.url)) return nil;
    NSMutableDictionary<NSString *, SPChange *> *known = [NSMutableDictionary new];
    for (SPHistoryStep *step in _undoSteps) {
        for (SPChange *change in step.changes) {
            if (change.restoringTrash && change.action == SPMove && change.sourceRevision && !change.pairedCopy &&
                change.parentIdentity && change.sourceParentIdentity)
                known[change.source.path] = change;
        }
    }
    NSMutableArray *matches = [NSMutableArray new];
    for (SPNode *node in items) {
        SPChange *change = known[node.url.path];
        if (![change.identity isEqual:node.identity]) {
            if (all) return nil;
            continue;
        }
        [matches addObject:change];
        [known removeObjectForKey:node.url.path];
    }
    return matches.count ? matches : nil;
}

- (void)consumeRestores:(NSSet<SPChange *> *)restored {
    for (NSInteger i = (NSInteger)_undoSteps.count - 1; i >= 0; --i) {
        SPHistoryStep *step = _undoSteps[i];
        NSMutableArray *left = [NSMutableArray new];
        for (SPChange *change in step.changes)
            if (![restored containsObject:change]) [left addObject:change];
        if (left.count == step.changes.count) continue;
        if (!left.count)
            [_undoSteps removeObjectAtIndex:i];
        else {
            SPHistoryStep *remaining = [SPHistoryStep step:left title:step.title];
            remaining.direction = step.direction;
            _undoSteps[i] = remaining;
        }
    }
}

- (void)notify {
    if (self.changed) self.changed();
}

- (BOOL)enqueue:(SPHistoryStep *)step completion:(SPBatchCompletion)completion {
    if (!step.changes.count) return NO;
    if (step.direction != Direction::Forward) {
        if (_current || step != (step.direction == Direction::Undo ? self.undo : self.redo)) return NO;
    } else if (step.changes.firstObject.restoringTrash) {
        if (_current) return NO;
        NSMutableSet *pending = [NSMutableSet setWithArray:step.changes];
        for (SPHistoryStep *record in _undoSteps)
            for (SPChange *change in record.changes) [pending removeObject:change];
        if (pending.count) return NO;
    }
    for (SPBatch *batch in _history.copy)
        if (batch.retry == step) [_history removeObjectIdenticalTo:batch];
    [_pending addObject:[[SPBatch alloc] initWithStep:step completion:completion]];
    if (_current)
        [self notify];
    else
        [self advance];
    return YES;
}

- (void)togglePause {
    if (_current.progress.paused)
        [_current.progress resume];
    else
        [_current.progress pause];
    [self notify];
}

- (void)record:(SPBatch *)batch {
    [_history insertObject:batch atIndex:0];
    if (_history.count > 24) [_history removeLastObject];
}

- (void)cancel:(SPBatch *)batch {
    if (!batch || batch.ended) return;
    if (batch == _current) {
        [batch.progress cancel];
    } else if ([_pending containsObject:batch]) {
        [_pending removeObjectIdenticalTo:batch];
        [batch.progress cancel];
        [batch finish:0 problems:@[]];
        batch.completion = nil;
        [self record:batch];
    }
    [self notify];
}

- (void)clearHistory {
    [_history removeAllObjects];
    [self notify];
}

- (void)recordStep:(SPHistoryStep *)step completed:(NSUInteger)count reverse:(NSArray<SPChange *> *)reverse {
    if (!count) return;
    BOOL undoing = step.direction == Direction::Undo;
    if (step.direction != Direction::Forward) {
        NSMutableArray *stack = undoing ? _undoSteps : _redoSteps;
        [stack removeLastObject];
        SPHistoryStep *remaining = [step remainingAfter:count];
        if (remaining) [stack addObject:remaining];
    } else {
        if (step.changes.firstObject.restoringTrash)
            [self consumeRestores:[NSSet setWithArray:[step.changes subarrayWithRange:NSMakeRange(0, count)]]];
        [_redoSteps removeAllObjects];
    }
    if (!reverse.count) return;
    SPHistoryStep *next = [SPHistoryStep step:reverse title:step.title];
    next.direction = undoing ? Direction::Redo : Direction::Undo;
    NSMutableArray *stack = undoing ? _redoSteps : _undoSteps;
    [stack addObject:next];
    if (stack.count > 32) [stack removeObjectAtIndex:0];
}

- (void)advance {
    _current = _pending.firstObject;
    if (!_current) {
        [self notify];
        return;
    }
    [_pending removeObjectAtIndex:0];
    SPBatch *batch = _current;
    SPHistoryStep *step = batch.step;
    BOOL verify = self.verifyCopies;
    dispatch_block_t changed = self.changed;
    [self notify];
    dispatch_async(_worker, ^{
        [batch runVerifying:verify
                    changed:changed
                   finished:^(NSArray<SPChange *> *reverse) {
                       [self recordStep:step completed:batch.completed reverse:reverse];
                       [self record:batch];
                       if (batch.completion) {
                           NSArray *done = [step.changes subarrayWithRange:NSMakeRange(0, batch.completed)];
                           batch.completion(batch, done);
                           batch.completion = nil;
                       }
                       [self advance];
                   }];
    });
}
@end
