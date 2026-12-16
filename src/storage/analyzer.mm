#import "storage/analyzer_private.hpp"
#import "network/network.hpp"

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
- (void)prepareWindow {
    if (self.window) return;
    [self menus];
    [self buildWindow];
    for (NSString *event in @[ NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification ])
        [desktop().notificationCenter addObserver:self selector:@selector(volumeLeft:) name:event object:nil];
}
- (void)volumeLeft:(NSNotification *)notification {
    NSURL *volume =
        notification.userInfo[NSWorkspaceVolumeOldURLKey] ?: notification.userInfo[NSWorkspaceVolumeURLKey];
    if (!volume.path.length) return;
    NSArray *location = @[ @{@"path" : volume.path} ];
    if (volumeContaining(location, _undo.source.path)) _undo = {};
    if (!volumeContaining(location, self.rootURL.path)) return;
    self.detached = YES;
    [self stop:nil];
    _selectionDetails = nil;
    ++_selectionGeneration;
    if (self.window.previewURL) {
        self.window.previewURL = nil;
        [QLPreviewPanel.sharedPreviewPanel orderOut:nil];
    }
    self.window.subtitle = @"Volume unavailable · Previous scan";
    self.window.representedURL = nil;
    [self.window.toolbar validateVisibleItems];
}
- (BOOL)windowShouldClose:(NSWindow *)window {
    return !self.moving;
}
- (void)windowWillClose:(NSNotification *)note {
    if (_report) _report->cancel = true;
}
- (void)home:(id)sender {
    [self start:NSFileManager.defaultManager.homeDirectoryForCurrentUser];
}
- (void)disk:(id)sender {
    [self start:[NSURL fileURLWithPath:@"/" isDirectory:YES]];
}
- (void)fullRefresh:(id)sender {
    if (self.moving) return;
    if (snapshot) snapshot->needsFullScan = true;
    [self refresh:nil];
}
- (void)pick:(id)sender {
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
- (void)measure:(NSMenuItem *)sender {
    if (![self enabled:@selector(measure:)]) return;
    Measure measure = sender.tag == 1 ? Measure::Logical : Measure::Allocated;
    if (measure == _measure) return;
    _measure = measure;
    [prefs() setBool:measure == Measure::Logical forKey:@"LogicalSize"];
    if (folder) [self start:self.rootURL remap:YES];
}
- (void)start:(NSURL *)url {
    [self start:url remap:NO];
}
- (void)start:(NSURL *)url remap:(BOOL)remap {
    if (self.moving || !url.isFileURL || !url.fileSystemRepresentation) return;
    if (_report) _report->cancel = true;
    url = url.standardizedURL;
    if ([url.path isEqualToString:@"/"] &&
        [NSFileManager.defaultManager fileExistsAtPath:@"/System/Volumes/Data/Users"])
        url = [NSURL fileURLWithPath:@"/System/Volumes/Data" isDirectory:YES];
    if (_progress && !_resuming.rootPath.empty() && [self.rootURL.path isEqual:url.path]) return;
    BOOL reuse = !self.detached && folder && [self.rootURL.path isEqualToString:url.path];
    self.detached = NO;
    if (!reuse || remap) [self.map fitMap];
    if (reuse)
        _resuming = ViewState(*snapshot, *folder, {owner, selection});
    else if (_resuming.rootPath != url.fileSystemRepresentation)
        _resuming = {};
    ViewState restore = _resuming;
    if (!remap) {
        _back.clear();
        _forward.clear();
    }
    if (restore.rootPath.empty()) {
        self.panels.selectedSegment = 0;
        self.search.stringValue = @"";
    }
    if (_progress) {
        _progress->cancel = true;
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
    Measure measure = _measure;
    NSArray<NSString *> *changed = remap ? @[] : _pendingFolders.allObjects;
    if (!remap) [_pendingFolders removeAllObjects];
    self.cancel.hidden = remap;
    self.status.hidden = YES;
    [self.map invalidateMap];
    [self.window.toolbar validateVisibleItems];
    self.shortcuts.hidden = _logo.hidden = self.choose.hidden = YES;
    self.empty.hidden = YES;
    [self.spinner startAnimation:nil];
    self.window.representedURL = url;
    self.window.title =
        [url.path isEqualToString:@"/System/Volumes/Data"] ? @"Startup Disk" : url.lastPathComponent;
    self.window.subtitle = remap ? @"Updating map…" : @"Scanning…";
    if (!remap)
        self.timer = [NSTimer scheduledTimerWithTimeInterval:.25
                                                     repeats:YES
                                                       block:^(NSTimer *) {
                                                           self.window.subtitle = [NSString
                                                               stringWithFormat:@"Scanning · %@ items",
                                                                                number(progress->entries.load())];
                                                       }];
    [self record:remap ? @"measure" : reuse ? @"reindex-start" : @"scan-start" detail:@""];
    unsigned workers = _settings.workers;
    auto start = std::chrono::steady_clock::now();
    dispatch_async(_scans, ^{
        @autoreleasepool {
            std::shared_ptr<Scan> result;
            try {
                if (remap) {
                    result = old;
                    changeMeasure(*result, measure);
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
                        char physical[PATH_MAX];
                        result =
                            scan(realpath(path.c_str(), physical) ? physical : path, *progress, workers, measure);
                    }
                }
            } catch (const std::exception &e) {
                result = std::make_shared<Scan>();
                result->error = e.what();
            }
            if (progress->cancel) result.reset();
            if (result && result->error.empty()) old.reset();
            auto ms =
                std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start)
                    .count();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_progress != progress) return;
                self->_progress.reset();
                [self.timer invalidate];
                self.timer = nil;
                [self.spinner stopAnimation:nil];
                self.cancel.hidden = YES;
                if (!result || !result->error.empty()) {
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
                        self.window.subtitle = progress->cancel ? @"Scan stopped" : @"";
                        self.shortcuts.hidden = self->_logo.hidden = self.choose.hidden = NO;
                        self.split.splitViewItems.firstObject.collapsed = YES;
                    }
                    [self.window.toolbar validateVisibleItems];
                    if (result && !progress->cancel) [self error:native(result->error)];
                    [self refreshIfNeeded];
                    return;
                }
                if (!remap)
                    [self record:@"indexed"
                          detail:[NSString stringWithFormat:@"%@ · %lld ms · %@ entries read · %@ skipped",
                                                            native(result->strategy), (long long)ms,
                                                            number(progress->entries), number(progress->skipped)]];
                self->snapshot = result;
                self.rootURL = directoryURL(native(result->path));
                self->_resuming = {};
                self->folder = restore.folder(*result);
                self->_skipped = result->skipped;
                if (!reuse) self.split.splitViewItems.firstObject.collapsed = NO;
                self->colorTime = time(nullptr);
                [self showFolder];
                auto item = restore.selection(*result);
                if (item.entry) [self selectOwner:item.owner entry:item.entry];
                [self refreshIfNeeded];
            });
        }
    });
}
- (void)showFolder {
    if (!folder->bytes) [self.map fitMap];
    selection = nullptr;
    [self updatePreview];
    owner = nullptr;
    self.status.hidden = NO;
    [self rebuildList];
    [self describe:nullptr entry:nullptr];
    [self.map invalidateMap];
    NSURL *url = directoryURL(native(pathOf(*snapshot, *folder)));
    self.window.title =
        [url.path isEqualToString:@"/System/Volumes/Data"] ? @"Startup Disk" : url.lastPathComponent;
    self.window.representedURL = self.detached ? nil : url;
    [self record:@"view-folder" detail:@""];
    NSString *detail =
        [NSString stringWithFormat:@"%@ %@ · %@ %@", sizeText(folder->bytes),
                                   _measure == Measure::Logical ? @"logical" : @"on disk",
                                   number(folder->descendants), folder->descendants == 1 ? @"item" : @"items"];
    self.window.subtitle = self.detached ? @"Volume unavailable · Previous scan"
                           : _skipped    ? [detail stringByAppendingFormat:@" · %@ unread", number(_skipped)]
                                         : detail;
    self.empty.stringValue = folder->unread                 ? @"Couldn’t read this folder"
                             : folder->items.empty()        ? @"No items to display"
                             : _measure == Measure::Logical ? @"No file contents"
                                                            : @"No allocated files";
    self.empty.hidden = folder->bytes != 0;
    [self.window.toolbar validateVisibleItems];
}
- (void)stop:(id)sender {
    if (_report) _report->cancel = true;
    self.refreshPending = NO;
    if (_progress) {
        _progress->cancel = true;
        [self record:@"scan-cancel" detail:@""];
    }
}
- (void)cancelOperation:(id)sender {
    if (_progress)
        [self stop:sender];
    else
        [self.map fitMap];
}
- (void)refreshIfNeeded {
    if (self.detached || !self.refreshPending || !self.rootURL || self.moving || _progress ||
        self.window.attachedSheet)
        return;
    self.refreshPending = NO;
    [self start:self.rootURL];
}
- (void)refreshFolders:(NSSet<NSString *> *)folders {
    if (self.detached) return;
    [_pendingFolders unionSet:folders];
    [self refresh:nil];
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
