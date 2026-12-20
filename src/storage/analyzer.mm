#import "storage/analyzer_private.hpp"
#import "storage/review_table.hpp"
#include "local_io.hpp"

@implementation SPAnalyzer
- (instancetype)init {
    if (!(self = [super init])) return nil;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults registerDefaults:@{
        @"Logging" : @NO,
        @"Workers" : @0,
        @"Overlay" : @0,
        @"MapTips" : @2,
        @"WheelSpeed" : @1
    }];
    _settings.workers = (unsigned)std::clamp<NSInteger>([defaults integerForKey:@"Workers"], 0, 32);
    _measure = [defaults boolForKey:@"LogicalSize"] ? Measure::Logical : Measure::Allocated;
    _pendingFolders = [NSMutableSet new];
    _settings.overlay = mode = static_cast<Overlay>(
        std::clamp<NSInteger>([defaults integerForKey:@"Overlay"], 0, std::size(palettes) - 1));
    _logging = _settings.logging = [defaults boolForKey:@"Logging"];
    _scans = dispatch_queue_create("io.spiral.scan", DISPATCH_QUEUE_SERIAL);
    _logQueue = dispatch_queue_create("io.spiral.log", DISPATCH_QUEUE_SERIAL);
    return self;
}
- (dispatch_queue_t)scanQueue {
    return _scans;
}
- (void)prepareWindow {
    if (self.window) return;
    [self applyAppearance];
    [self menus];
    [self buildWindow];
    for (NSString *event in @[ NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification ])
        [desktop().notificationCenter addObserver:self selector:@selector(volumeLeft:) name:event object:nil];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [self prepareWindow];
    NSApp.servicesProvider = self;
    [self.window makeKeyAndOrderFront:nil];
    NSArray<NSString *> *args = NSProcessInfo.processInfo.arguments;
    if (!_incoming && args.count > 1 && ![args[1] hasPrefix:@"-"])
        _incoming = [NSURL fileURLWithPath:args[1] isDirectory:NO];
    if (_incoming) {
        [self application:NSApp openURLs:@[ _incoming ]];
        _incoming = nil;
    }
}
- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url.isFileURL) return;
    if (!self.window) {
        _incoming = url;
        return;
    }
    [self.window makeKeyAndOrderFront:nil];
    if (self.moving || self.window.attachedSheet) {
        NSBeep();
        return;
    }
    if (url.hasDirectoryPath) {
        [self start:url];
        return;
    }
    NSUInteger generation = ++_openGeneration;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LocalIO local;
        BOOL directory = NO;
        NSURL *target = [files() fileExistsAtPath:url.path isDirectory:&directory] && !directory
                            ? url.URLByDeletingLastPathComponent
                            : url;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation == self->_openGeneration && self.window.isVisible) [self start:target];
        });
    });
}
- (void)scanSelection:(NSPasteboard *)pasteboard userData:(NSString *)action error:(NSString **)error {
    NSArray *urls = [pasteboard readObjectsForClasses:@[ NSURL.class ]
                                              options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (urls.count != 1 || self.moving || self.window.attachedSheet) {
        if (error) *error = urls.count != 1 ? @"Choose one file or folder." : @"Finish the current action first.";
        return;
    }
    [self application:NSApp openURLs:urls];
}
- (NSMenu *)applicationDockMenu:(NSApplication *)sender {
    NSMenu *menu = [NSMenu new];
    command(menu, @"Scan Folder…", @selector(pick:), @"", self);
    command(menu, @"Scan Home Folder", @selector(home:), @"", self);
    command(menu, @"Scan Startup Disk", @selector(disk:), @"", self);
    return menu;
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    [self.window makeKeyAndOrderFront:nil];
    return YES;
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app {
    return YES;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (self.moving || (_report && !_report->requestCancel())) {
        [self.window makeKeyAndOrderFront:nil];
        return NSTerminateCancel;
    }
    [self stop:nil];
    return NSTerminateNow;
}
- (void)closeComparisonPreview {
    NSResponder *responder = self.comparison.window.initialFirstResponder;
    if ([responder isKindOfClass:SPReviewTable.class]) [(SPReviewTable *)responder closePreview];
}
- (void)volumeLeft:(NSNotification *)notification {
    NSURL *volume =
        notification.userInfo[NSWorkspaceVolumeOldURLKey] ?: notification.userInfo[NSWorkspaceVolumeURLKey];
    if (!volume.path.length) return;
    auto onVolume = [&](NSURL *url) {
        return [url.path isEqual:volume.path] || [url.path hasPrefix:[volume.path stringByAppendingString:@"/"]];
    };
    _undo.erase(std::remove_if(_undo.begin(), _undo.end(),
                               [&](const auto &item) { return !item.empty() && onVolume(item.front().source); }),
                _undo.end());
    if (!onVolume(self.rootURL)) {
        [_departedVolumes addObject:volume.path];
        return;
    }
    self.detached = YES;
    [self stop:nil];
    [self closePreview];
    [self closeComparisonPreview];
    self.window.subtitle = folder ? @"Volume unavailable · Previous scan" : @"Volume unavailable";
    self.window.representedURL = nil;
    [self.window.toolbar validateVisibleItems];
}
- (BOOL)windowShouldClose:(NSWindow *)window {
    return !self.moving && (!_report || _report->requestCancel());
}
- (void)windowWillClose:(NSNotification *)note {
    [self stop:nil];
    [self closePreview];
    [self.comparison close];
    [self.preferences close];
}
- (void)home:(id)sender {
    [self start:NSFileManager.defaultManager.homeDirectoryForCurrentUser];
}
- (void)disk:(id)sender {
    [self start:startupDisk()];
}
- (void)fullRefresh:(id)sender {
    if (self.moving) return;
    if (snapshot) snapshot->needsFullScan = true;
    [self refresh:nil];
}
- (void)pick:(id)sender {
    if (self.moving || self.window.attachedSheet) return;
    [self.window makeKeyAndOrderFront:nil];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.prompt = @"Scan";
    [panel beginSheetModalForWindow:self.window
                  completionHandler:^(NSModalResponse r) {
                      if (r == NSModalResponseOK) [self start:panel.URL];
                  }];
}
- (void)record:(NSString *)event detail:(NSString *)detail {
    if (!_settings.logging) return;
    dispatch_async(_logQueue, ^{
        logEvent(self->_logging.load(), event.UTF8String, detail.UTF8String ?: "");
    });
}
- (void)error:(NSString *)text {
    [self record:@"error" detail:@""];
    NSAlert *alert = [NSAlert new];
    alert.messageText = text;
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}
- (void)saveMeasure:(Measure)measure {
    _measure = measure;
    [prefs() setBool:measure == Measure::Logical forKey:@"LogicalSize"];
}
- (void)measure:(NSMenuItem *)sender {
    if (![self enabled:@selector(measure:)]) return;
    Measure measure = sender.tag == 1 ? Measure::Logical : Measure::Allocated;
    if (measure == _measure) return;
    if (folder)
        [self start:self.rootURL remap:YES measure:measure];
    else
        [self saveMeasure:measure];
}
- (void)start:(NSURL *)url {
    [self start:url remap:NO measure:_measure];
}
- (void)showProgress:(const Progress &)progress {
    using Stage = Progress::Stage;
    auto stage = progress.stage.load();
    auto count = progress.entries.load(std::memory_order_relaxed);
    auto done = stage == Stage::Volume ? count : progress.completed.load();
    auto total = progress.total.load();
    self.scanCount.stringValue =
        [NSString stringWithFormat:@"%@ %@", number(count), count == 1 ? @"item" : @"items"];
    NSString *detail = @"Preparing…";
    NSString *hint = nil;
    bool measured = total > 1 && done < total && stage != Stage::Preparing && stage != Stage::Mapping;
    double percent = measured ? 100.0 * done / total : 0;
    if (stage == Stage::Volume) {
        detail = measured ? [NSString stringWithFormat:@"≈%.0f%% scanned", floor(percent)] : @"Scanning…";
        hint = [NSString
            stringWithFormat:@"Estimated from %@ items reported by the volume. Some may be inaccessible.",
                             number(total)];
    } else if (stage == Stage::Folders) {
        detail = total == 1 ? @"Reading folder…"
                            : [NSString stringWithFormat:@"%@ of %@ known folders", number(done), number(total)];
        hint = @"The total grows as Spiral discovers subfolders.";
    } else if (stage == Stage::Changes && total) {
        detail = total == 1 ? @"Checking changes…"
                            : [NSString stringWithFormat:@"%@ of %@ changes checked", number(done), number(total)];
    } else if (stage == Stage::Mapping) {
        detail = @"Building map…";
    }
    self.scanDetail.stringValue = detail;
    self.scanProgress.toolTip = self.scanDetail.toolTip = hint;
    self.scanProgress.hidden = !measured;
    self.scanProgress.doubleValue = percent;
    self.spinner.hidden = measured;
    if (measured)
        [self.spinner stopAnimation:nil];
    else
        [self.spinner startAnimation:nil];
}
- (void)start:(NSURL *)url remap:(BOOL)remap measure:(Measure)measure {
    if (self.moving || _duplicateReview || self.window.attachedSheet || !url.isFileURL ||
        !url.fileSystemRepresentation)
        return;
    ++_openGeneration;
    [self.window makeKeyAndOrderFront:nil];
    if (_report) _report->requestCancel();
    url = url.standardizedURL;
    if ([url.path isEqualToString:@"/"]) url = startupDisk();
    if (_progress && !_resuming.rootPath.empty() && [self.rootURL.path isEqual:url.path]) return;
    [self closeComparisonPreview];
    BOOL reuse = !self.detached && folder && [self.rootURL.path isEqualToString:url.path];
    _departedVolumes = reuse ? nil : [NSMutableSet new];
    self.detached = NO;
    if (!reuse || remap) [self.map fitMap];
    if (reuse)
        _resuming = ViewState(*snapshot, *folder, {owner, selection});
    else if (_resuming.rootPath != url.fileSystemRepresentation)
        _resuming = {};
    ViewState restore = _resuming;
    if (!reuse) {
        _back.clear();
        _forward.clear();
    }
    if (restore.rootPath.empty()) {
        self.panels.selectedSegment = 0;
        self.search.stringValue = @"";
    }
    if (_progress && _progress->requestCancel()) {
        [self record:@"scan-cancel" detail:@""];
    }
    [self.timer invalidate];
    self.rootURL = url;
    auto progress = std::make_shared<Progress>();
    _progress = progress;
    std::string path = url.fileSystemRepresentation;
    folder = owner = nullptr;
    selection = nullptr;
    [self updatePreview];
    [self rebuildList];
    __block auto old = std::move(snapshot);
    NSArray<NSString *> *changed = remap ? @[] : _pendingFolders.allObjects;
    if (!remap) [_pendingFolders removeAllObjects];
    self.cancel.hidden = remap;
    self.cancel.enabled = YES;
    self.scanCount.hidden = remap;
    [self showProgress:*progress];
    if (remap) self.scanDetail.stringValue = @"Updating map…";
    self.status.hidden = YES;
    [self.map invalidateMap];
    [self.window.toolbar validateVisibleItems];
    [self showWelcome:NO];
    self.empty.hidden = YES;
    self.busy.hidden = NO;
    self.window.representedURL = url;
    self.window.title = titleFor(url);
    self.window.subtitle = remap ? @"Updating map…" : @"Scanning…";
    auto start = std::chrono::steady_clock::now();
    if (!remap) {
        void (^updateCount)(NSTimer *) = ^(NSTimer *) {
            if (self->_progress != progress || progress->cancel || self.detached) return;
            [self showProgress:*progress];
            self.cancel.enabled = !progress->committed();
            auto seconds =
                std::chrono::duration_cast<std::chrono::seconds>(std::chrono::steady_clock::now() - start).count();
            self.window.subtitle = [NSString
                stringWithFormat:@"Scanning · %lld:%02lld", (long long)seconds / 60, (long long)seconds % 60];
        };
        self.timer = [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:updateCount];
    }
    [self record:remap ? @"measure" : reuse ? @"reindex-start" : @"scan-start" detail:@""];
    unsigned workers = _settings.workers;
    dispatch_async(_scans, ^{
        @autoreleasepool {
            __block std::shared_ptr<Scan> result;
            try {
                if (remap) {
                    if (progress->beginCommit()) {
                        result = old;
                        changeMeasure(*result, measure);
                    }
                } else if (reuse) {
                    std::vector<std::string> paths;
                    for (NSString *folderPath in changed) {
                        const char *name = folderPath.fileSystemRepresentation;
                        if (name) paths.emplace_back(name);
                    }
                    result = reindex(old, *progress, workers, paths);
                } else {
                    old.reset();
                    if (!progress->cancel) {
                        // Use the same physical root as the file-system journal. Foundation
                        // can abbreviate /private/var to /var, forcing a full rescan.
                        LocalIO local;
                        char physical[PATH_MAX];
                        result =
                            scan(realpath(path.c_str(), physical) ? physical : path, *progress, workers, measure);
                    }
                }
            } catch (const std::exception &e) {
                result = std::make_shared<Scan>();
                result->error = e.what();
            }
            auto ms =
                std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start)
                    .count();
            dispatch_async(dispatch_get_main_queue(), ^{
                auto releaseScans = ^{
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                        old.reset();
                        result.reset();
                    });
                };
                if (self->_progress != progress) {
                    releaseScans();
                    return;
                }
                // A symlink can put the physical root on a different volume
                // from the requested path. Check events since this scan began.
                if (result && self->_departedVolumes.count) {
                    NSString *physical = native(result->path);
                    for (NSString *volume in self->_departedVolumes)
                        if ([physical isEqual:volume] ||
                            [physical hasPrefix:[volume stringByAppendingString:@"/"]]) {
                            self.detached = YES;
                            progress->requestCancel();
                            break;
                        }
                }
                self->_departedVolumes = nil;
                self->_progress.reset();
                [self.timer invalidate];
                self.timer = nil;
                [self.spinner stopAnimation:nil];
                self.busy.hidden = YES;
                self.scanCount.hidden = YES;
                self.cancel.hidden = YES;
                bool canceled = progress->cancel;
                if (canceled || !result || !result->error.empty()) {
                    if (old) {
                        if (changed.count) old->needsFullScan = true;
                        self->snapshot = old;
                        self->folder = restore.folder(*old);
                        self->_resuming = {};
                        [self showFolder];
                        auto item = restore.selection(*old);
                        if (item.entry) [self selectOwner:item.owner entry:item.entry];
                        self.window.subtitle =
                            self.detached ? @"Volume unavailable · Previous scan" : @"Previous scan";
                    } else {
                        self->_resuming = {};
                        self.window.subtitle = self.detached ? @"Volume unavailable"
                                               : canceled    ? @"Scan stopped"
                                                             : @"";
                        self.window.representedURL = nil;
                        self.window.title = @"Spiral";
                        [self showWelcome:YES];
                    }
                    [self.window.toolbar validateVisibleItems];
                    if (result && !canceled && !self.detached) [self error:native(result->error)];
                    [self refreshIfNeeded];
                    releaseScans();
                    return;
                }
                if (!remap)
                    [self record:@"indexed"
                          detail:[NSString stringWithFormat:@"%@ · %lld ms · %@ entries read · %@ skipped",
                                                            native(result->strategy), (long long)ms,
                                                            number(progress->entries), number(progress->skipped)]];
                self->snapshot = result;
                if (remap) [self saveMeasure:result->measure];
                self.rootURL = directoryURL(native(result->path));
                self->_resuming = {};
                self->folder = restore.folder(*result);
                if (!reuse) self.split.splitViewItems.firstObject.collapsed = NO;
                self->colorTime = time(nullptr);
                [self showFolder];
                auto item = restore.selection(*result);
                if (item.entry) [self selectOwner:item.owner entry:item.entry];
                [self refreshIfNeeded];
                releaseScans();
            });
        }
    });
}
- (void)showFolder {
    self.window.toolbar.visible = YES;
    if (!folder->bytes) [self.map fitMap];
    selection = nullptr;
    [self updatePreview];
    owner = nullptr;
    self.status.hidden = NO;
    [self rebuildList];
    [self describe:nullptr entry:nullptr];
    [self.map invalidateMap];
    NSURL *url = directoryURL(native(pathOf(*snapshot, *folder)));
    self.window.title = titleFor(url);
    self.window.representedURL = self.detached ? nil : url;
    [self record:@"view-folder" detail:@""];
    NSString *detail =
        [NSString stringWithFormat:@"%@ %@ · %@ %@", sizeText(folder->bytes),
                                   snapshot->measure == Measure::Logical ? @"logical" : @"on disk",
                                   number(folder->descendants), folder->descendants == 1 ? @"item" : @"items"];
    self.window.subtitle = self.detached ? @"Volume unavailable · Previous scan"
                           : folder->skipped
                               ? [detail stringByAppendingFormat:@" · %@ unread", number(folder->skipped)]
                               : detail;
    self.empty.stringValue = folder->offline                         ? @"Cloud-only folder"
                             : folder->unread                        ? @"Couldn’t read this folder"
                             : folder->items.empty()                 ? @"No items to display"
                             : snapshot->measure == Measure::Logical ? @"No file contents"
                                                                     : @"No allocated files";
    self.empty.hidden = folder->bytes != 0;
    [self.window.toolbar validateVisibleItems];
}
- (void)stop:(id)sender {
    ++_openGeneration;
    if (_verification) {
        _verification->cancel = true;
        self.stopVerification.enabled = NO;
    }
    if (_report) _report->requestCancel();
    [_duplicateReview cancel];
    self.refreshPending = NO;
    if (_progress && !_progress->cancel && _progress->requestCancel()) {
        self.cancel.enabled = NO;
        [self.timer invalidate];
        self.timer = nil;
        self.scanProgress.hidden = YES;
        self.spinner.hidden = NO;
        [self.spinner startAnimation:nil];
        self.scanDetail.stringValue = @"Stopping…";
        if (!self.detached) self.window.subtitle = @"Stopping…";
        [self record:@"scan-cancel" detail:@""];
    }
}
- (void)cancelOperation:(id)sender {
    if (_progress || _report || _verification || _duplicateReview)
        [self stop:sender];
    else
        [self.map fitMap];
}
- (void)refreshIfNeeded {
    if (self.detached || !self.refreshPending || !self.rootURL || self.moving || _progress || _duplicateReview ||
        self.window.attachedSheet)
        return;
    self.refreshPending = NO;
    [self start:self.rootURL];
}
- (void)refresh:(id)sender {
    if (!self.rootURL || self.detached) return;
    self.refreshPending = YES;
    [self refreshIfNeeded];
}
- (void)windowDidEndSheet:(NSNotification *)notification {
    [self refreshIfNeeded];
}
@end
