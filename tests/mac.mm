#import "storage/analyzer_private.hpp"
#import "files/duplicates.hpp"
#include <cassert>
#include <filesystem>
#include <fstream>

namespace fs = std::filesystem;
static fs::path fixture;
static fs::path target;

@interface SPAnalyzer (TestScanQueue)
- (void)waitForScanWork;
- (dispatch_semaphore_t)holdScanWork;
@end

@implementation SPAnalyzer (TestScanQueue)
- (void)waitForScanWork {
    dispatch_sync(_scans, ^{
                  });
}
- (dispatch_semaphore_t)holdScanWork {
    auto gate = dispatch_semaphore_create(0);
    dispatch_async(_scans, ^{
        dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
    });
    return gate;
}
@end

static NSButton *button(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [((NSButton *)view).title isEqual:title]) return (NSButton *)view;
    for (NSView *child in view.subviews)
        if (NSButton *found = button(child, title)) return found;
    return nil;
}

static void checkStatus(SPAnalyzer *app, BOOL visible) {
    [app.window.contentView layoutSubtreeIfNeeded];
    NSView *area = app.map.superview;
    assert(app.status.hidden == !visible);
    assert(NSHeight(area.bounds) > 0 && NSWidth(app.map.frame) == NSWidth(area.bounds));
    assert(NSHeight(app.map.frame) + (visible ? NSHeight(app.status.frame) : 0) == NSHeight(area.bounds));
    if (visible) {
        assert(app.status.superview == area && NSHeight(app.status.frame) > 0);
        assert(NSWidth(app.status.frame) == NSWidth(app.map.frame));
        assert(!NSIntersectsRect(app.map.frame, app.status.frame));
    }
}

static void checkProgress(SPAnalyzer *app) {
    Progress p;
    p.stage = Progress::Stage::Volume;
    p.total = 2400000;
    for (uint64_t n : {574321, 1200000, 2087660}) {
        p.entries = n;
        [app showProgress:p];
        [app.window.contentView layoutSubtreeIfNeeded];
        assert(NSWidth(app.scanCount.frame) >= app.scanCount.intrinsicContentSize.width);
        assert(!app.scanProgress.hidden && !app.scanProgress.indeterminate && NSWidth(app.scanProgress.frame) > 0);
        assert(NSContainsRect(app.map.bounds, [app.scanProgress convertRect:app.scanProgress.bounds
                                                                     toView:app.map]));
        assert(fabs(app.scanProgress.doubleValue / app.scanProgress.maxValue - double(n) / p.total) < 1e-6);
    }
    p.stage = Progress::Stage::Folders;
    p.completed = 120432;
    p.total = 240864;
    [app showProgress:p];
    [app.window.contentView layoutSubtreeIfNeeded];
    assert(NSWidth(app.scanDetail.frame) >= app.scanDetail.intrinsicContentSize.width);
    assert(app.scanProgress.doubleValue == app.scanProgress.maxValue / 2);
    p.stage = Progress::Stage::Mapping;
    [app showProgress:p];
    assert(app.scanProgress.hidden && !app.spinner.hidden &&
           [app.scanDetail.stringValue isEqual:@"Building map…"]);
}

@interface TestApp : SPAnalyzer
@end

@implementation TestApp
- (void)testStartupDisk {
    using namespace std::chrono;
    __block auto start = steady_clock::now();
    __block int stage = 0;
    __block NSString *lastCount = nil;
    __block double lastChange = 0;
    [self.startup performClick:nil];
    void (^check)(NSTimer *) = ^(NSTimer *timer) {
        double seconds = duration<double>(steady_clock::now() - start).count();
        if (!self->snapshot) {
            assert(self.status.hidden);
            if (![lastCount isEqual:self.scanCount.stringValue]) {
                [self.window.contentView layoutSubtreeIfNeeded];
                assert(NSWidth(self.scanCount.frame) >= self.scanCount.intrinsicContentSize.width);
                lastChange = seconds;
                lastCount = self.scanCount.stringValue;
                printf("\r%6.1fs %s  %s  ", seconds, lastCount.UTF8String, self.scanDetail.stringValue.UTF8String);
                fflush(stdout);
            }
            if (seconds - lastChange > 90) {
                fputs("\nStartup Disk progress stalled\n", stderr);
                exit(1);
            }
            return;
        }
        const auto &scan = *self->snapshot;
        assert(scan.error.empty() && fs::equivalent(scan.path, startupDisk().fileSystemRepresentation));
        assert(self->folder == &scan.root && scan.root.descendants && scan.skipped == scan.root.skipped);
        assert([self.window.title isEqual:@"Startup Disk"] && self.window.toolbar.visible);
        assert(self.busy.hidden && self.welcome.hidden && !self.split.splitViewItems.firstObject.collapsed);
        checkStatus(self, YES);
        assert(self.table.numberOfRows == NSInteger(scan.root.items.size()));
        assert(stage == 1 || scan.strategy == "full");
        printf("\n%s in %.3fs, %llu items, %llu unread, %llu cloud only\n", scan.strategy.c_str(), seconds,
               (unsigned long long)scan.root.descendants, (unsigned long long)scan.skipped,
               (unsigned long long)scan.root.cloudOnly);
        start = steady_clock::now();
        lastChange = 0;
        lastCount = nil;
        if (++stage == 1)
            [self refresh:nil];
        else if (stage == 2)
            [self fullRefresh:nil];
        else {
            [timer invalidate];
            [NSApp terminate:nil];
        }
    };
    [NSTimer scheduledTimerWithTimeInterval:.1 repeats:YES block:check];
}
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [super applicationDidFinishLaunching:note];
    checkStatus(self, NO);
    if (fixture.empty()) {
        [self testStartupDisk];
        return;
    }
    NSURL *root = [NSURL fileURLWithPath:native(fixture.string()) isDirectory:YES];
    NSURL *report = childURL(root.URLByDeletingLastPathComponent, @"Report.csv");
    assert(self.window && self.welcome && !self.welcome.hidden);
    assert(self.startup.action == @selector(disk:) && self.freeSpace.stringValue.length);
    assert(self.busy.hidden && button(self.welcome, @"Scan Folder…").action == @selector(pick:));
    assert(NSApp.mainMenu == self.diskMenu);
    auto *file = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
    assert([file itemWithTitle:@"Scan Folder…"] && [file itemWithTitle:@"Compare with Report…"]);
    assert(![file itemWithTitle:@"Browse in Spiral"] && ![file itemWithTitle:@"New Tab"]);
    [self application:NSApp openURLs:@[ root ]];
    assert(!self.busy.hidden && !self.scanCount.hidden && self.welcome.hidden);
    checkStatus(self, NO);
    checkProgress(self);
    [self start:root];
    assert(self.scanProgress.hidden && !self.spinner.hidden);
    [self waitForScanWork];
    [self volumeLeft:[NSNotification notificationWithName:NSWorkspaceDidUnmountNotification
                                                   object:nil
                                                 userInfo:@{NSWorkspaceVolumeURLKey : root}]];
    assert(self.detached && !self.timer && [self.window.subtitle isEqual:@"Volume unavailable"]);
    __block int stage = 0;
    __block unsigned ticks = 0;
    __block const Scan *previous = nullptr;
    __block bool retriedMeasure = false;
    __block bool checkedAlias = false;
    __block ino_t initialReport = 0;
    void (^advance)(NSTimer *) = ^(NSTimer *) {
        if (++ticks > 450) {
            NSLog(@"Timeout at stage %d", stage);
            exit(1);
        }
        switch (stage) {
        case 0:
            if (!self.cancel.hidden) return;
            assert(!self->snapshot && !self.timer && self.busy.hidden && !self.welcome.hidden);
            assert(self.detached && [self.window.subtitle isEqual:@"Volume unavailable"]);
            checkStatus(self, NO);
            if (!checkedAlias) {
                checkedAlias = true;
                auto alias = fixture.parent_path() / "Alias";
                fs::create_directory_symlink(fixture, alias);
                [self start:[NSURL fileURLWithPath:native(alias.string()) isDirectory:YES]];
                [self waitForScanWork];
                [self volumeLeft:[NSNotification notificationWithName:NSWorkspaceDidUnmountNotification
                                                               object:nil
                                                             userInfo:@{NSWorkspaceVolumeURLKey : root}]];
                return;
            }
            [self start:root];
            break;
        case 1: {
            if (!self->snapshot) return;
            assert(self->folder->descendants == 3);
            assert(self.overlays.numberOfItems == std::size(palettes));
            [self.window setContentSize:NSMakeSize(650, 390)];
            [self.window.contentView layoutSubtreeIfNeeded];
            [self.split.splitView setPosition:480 ofDividerAtIndex:0];
            checkStatus(self, YES);
            // Keep a folder under the cursor as the map zooms, then open it.
            NSRect box = NSInsetRect(self.map.bounds, 4, 4);
            auto tiles = layout(*self->folder, {NSMinX(box), NSMinY(box), NSWidth(box), NSHeight(box)});
            const Entry *clicked = nullptr;
            for (const auto &tile : tiles) {
                if (!tile.entry || !tile.entry->folder) continue;
                auto r = tile.rect;
                auto p = NSMakePoint(r.x + r.w / 2, r.y + (tile.header ? 6 : r.h / 2));
                [self.map zoomBy:1.4 at:p];
                auto location = [self.map convertPoint:p toView:nil];
                auto event = ^(NSEventType type) {
                    return [NSEvent mouseEventWithType:type
                                              location:location
                                         modifierFlags:0
                                             timestamp:0
                                          windowNumber:self.window.windowNumber
                                               context:nil
                                           eventNumber:1
                                            clickCount:2
                                              pressure:1];
                };
                clicked = tile.entry;
                [self.map mouseDown:event(NSEventTypeLeftMouseDown)];
                [self.map mouseUp:event(NSEventTypeLeftMouseUp)];
                assert(self->folder == clicked->folder.get());
                [self back:nil];
                [self selectOwner:nullptr entry:nullptr];
                break;
            }
            assert(clicked);
            [self.map invalidateMap];
            for (NSUInteger i = 0; i < std::size(palettes); ++i) {
                auto *item = [self.overlays itemAtIndex:i];
                assert([item.title isEqualToString:@(palettes[i].title)]);
                assert([item.keyEquivalent isEqualToString:@(i + 1).stringValue]);
                assert([NSApp sendAction:item.action to:item.target from:item]);
                assert(self->mode == static_cast<Overlay>(i));
                assert([self.detail.stringValue isEqualToString:item.title]);
                assert([self validateMenuItem:item] && item.state == NSControlStateValueOn);
                [self.map displayIfNeeded];
            }
            for (const auto &e : self->folder->items)
                if (e.folder) {
                    [self navigate:e.folder.get()];
                    break;
                }
            assert([self enabled:@selector(back:)]);
            [self back:nil];
            assert(![self enabled:@selector(back:)] && [self enabled:@selector(forward:)]);
            [self forward:nil];
            assert(![self enabled:@selector(forward:)]);
            [self back:nil];
            self.panels.selectedSegment = int(Panel::Types);
            self.search.stringValue = @"Report";
            [self panelChanged:nil];
            break;
        }
        case 2:
            if (self->listing.busy()) return;
            assert(self->listing.size() == 1 && self->listing.type(0)->count == 1);
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            assert(self->highlight);
            assert([self.map.accessibilityValue containsString:@".txt"] &&
                   [self.map.accessibilityValue containsString:@"files"]);
            [self activateRow:self.table];
            break;
        case 3: {
            if (self->listing.busy()) return;
            assert(self->listing.size() == 1);
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            assert(self->selection);
            [self activateRow:self.table];
            assert(self->folder->parent && self->selection);
            [self preview:nil];
            [self preview:nil];
            previous = self->snapshot.get();
            [self fullRefresh:nil];
            checkProgress(self);
            [self waitForScanWork];
            [self stop:nil];
            assert(!self.cancel.enabled && [self.scanDetail.stringValue isEqual:@"Stopping…"]);
            checkStatus(self, NO);
            break;
        }
        case 4:
            if (!self->snapshot) return;
            if (previous) {
                assert(self->snapshot.get() == previous && self->selection && self->folder->parent);
                assert(!self.window.previewURL && [self.window.subtitle isEqual:@"Previous scan"]);
                previous = nullptr;
                [self refresh:nil];
                return;
            }
            checkStatus(self, YES);
            assert(self->selection && self->folder->parent);
            [self up:nil];
            assert(self->selection->folder &&
                   fs::equivalent(pathOf(*self->snapshot, *self->owner, self->selection), target));
            [self trash:nil];
            assert(self.moving);
            [self start:root];
            [self enter:nil];
            assert(self->folder == &self->snapshot->root);
            break;
        case 5:
            if (!self.window.attachedSheet) return;
            [self.window endSheet:self.window.attachedSheet returnCode:NSAlertFirstButtonReturn];
            break;
        case 6:
            if (self.moving || self.window.attachedSheet) return;
            assert(fs::exists(target));
            [self trash:nil];
            break;
        case 7:
            if (!self.window.attachedSheet) return;
            [self.window endSheet:self.window.attachedSheet returnCode:NSAlertSecondButtonReturn];
            [self enter:nil];
            break;
        case 8:
            if (self.moving || !self->snapshot || self.window.attachedSheet) return;
            assert(!fs::exists(target));
            assert(self->folder->descendants == 1);
            assert([self enabled:@selector(restore:)]);
            [self restore:nil];
            break;
        case 9: {
            if (self.moving || !self->snapshot || self.window.attachedSheet) return;
            assert(fs::exists(target / "Report.txt") && self->folder->descendants == 3);
            [self getInfo:nil];
            break;
        }
        case 10: {
            if (!self.window.attachedSheet) return;
            NSButton *done = button(self.window.attachedSheet.contentView, @"Done");
            assert(done);
            [done performClick:nil];
            break;
        }
        case 11: {
            if (self.window.attachedSheet) return;
            [self settings:nil];
            assert(self.preferences.visible);
            [self.preferences close];
            auto gate = [self holdScanWork];
            [self measure:[self.measureMenu itemAtIndex:1]];
            [self stop:nil];
            dispatch_semaphore_signal(gate);
            break;
        }
        case 12:
            if (!self->snapshot) return;
            if (!retriedMeasure) {
                assert(self->snapshot->measure == Measure::Allocated);
                NSMenuItem *allocated = [self.measureMenu itemAtIndex:0];
                [self validateMenuItem:allocated];
                assert(allocated.state == NSControlStateValueOn);
                retriedMeasure = true;
                [self measure:[self.measureMenu itemAtIndex:1]];
                return;
            }
            assert(self->snapshot->measure == Measure::Logical && self->folder->bytes == 10);
            [self reportAt:report compare:NO];
            break;
        case 13: {
            if (self.reporting) return;
            assert(fs::file_size(report.fileSystemRepresentation) > 100);
            struct stat saved{};
            assert(!stat(report.fileSystemRepresentation, &saved) && (saved.st_mode & 0777) == 0600);
            if (!initialReport) {
                initialReport = saved.st_ino;
                auto gate = [self holdScanWork];
                [self reportAt:report compare:NO];
                [self stop:nil];
                dispatch_semaphore_signal(gate);
                return;
            }
            assert(saved.st_ino == initialReport);
            std::ofstream(fixture / "Second.txt") << "hello";
            std::ofstream(fixture / "Third.txt") << "hello";
            [self refresh:nil];
            break;
        }
        case 14:
            if (!self->snapshot) return;
            assert(self->folder->descendants == 5 && self->folder->bytes == 20);
            [self reportAt:report compare:YES];
            break;
        case 15: {
            if (self.reporting) return;
            NSWindow *changes = self.comparison.window;
            assert(changes.visible);
            NSTableView *table = (NSTableView *)changes.initialFirstResponder;
            assert(table.numberOfRows == 2);
            [table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            [NSApp sendAction:table.doubleAction to:table.target from:table];
            stage = 149;
            break;
        }
        case 150:
            if (!self->selection) return;
            if (std::string_view(self->owner->name(*self->selection)) != "Second.txt") return;
            assert(self->selection->regular && self->owner == &self->snapshot->root);
            [self.comparison close];
            [self.map fitMap];
            [self duplicates:nil];
            stage = 15;
            break;
        case 16: {
            NSButton *extras = button(self.window.attachedSheet.contentView, @"Select Extra Copies");
            if (!extras || extras.hidden) return;
            [extras performClick:nil];
            NSButton *trash = button(self.window.attachedSheet.contentView, @"Move to Trash…");
            assert(trash.enabled);
            [trash performClick:nil];
            break;
        }
        case 17: {
            NSWindow *review = self.window.attachedSheet;
            if (!review.attachedSheet) return;
            [review endSheet:review.attachedSheet returnCode:NSAlertSecondButtonReturn];
            break;
        }
        case 18:
            if (self.moving || !self->snapshot || self.window.attachedSheet || self->folder->descendants != 3)
                return;
            assert(self->folder->bytes == 10 && fs::exists(target / "Report.txt"));
            assert([self enabled:@selector(restore:)]);
            [self restore:nil];
            break;
        case 19: {
            if (self.moving || !self->snapshot || self.window.attachedSheet) return;
            assert(fs::exists(fixture / "Second.txt") && fs::exists(fixture / "Third.txt"));
            assert(self->folder->bytes == 20);
            SPDuplicateScan *duplicates = [SPDuplicateScan new];
            [duplicates scan:*self->snapshot
                      folder:*self->folder
                   cancelled:^BOOL {
                       return NO;
                   }
                    progress:nil];
            assert(duplicates.groups.count == 1);
            NSArray<SPDuplicateFile *> *copies = duplicates.groups.firstObject.copies;
            assert(copies.count == 3 && [copies[0] matches:copies[1] cancelled:nil]);
            std::ofstream(copies[1].url.fileSystemRepresentation) << "other";
            assert(![copies[0] matches:copies[1] cancelled:nil]);
            NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
            assert([board writeObjects:@[ directoryURL(native(target.string())) ]]);
            NSString *error = nil;
            [self scanSelection:board userData:nil error:&error];
            assert(!error);
            [board releaseGlobally];
            break;
        }
        case 20:
            if (!self->snapshot) return;
            assert(self->folder->descendants == 1 && fs::equivalent(self->snapshot->path, target));
            std::ofstream(target / "Other.txt") << "hello";
            std::ofstream(target / "A.bin") << "abc";
            std::ofstream(target / "B.bin") << "def";
            [self refresh:nil];
            break;
        case 21: {
            if (!self->snapshot) return;
            SPDuplicateScan *pairs = [SPDuplicateScan new];
            [pairs scan:*self->snapshot
                   folder:*self->folder
                cancelled:^BOOL {
                    return NO;
                }
                 progress:nil];
            assert(pairs.compared == 4 && pairs.groups.count == 1 && pairs.groups.firstObject.bytesPerCopy == 5);
            std::ofstream(target / "Other.txt") << "longer";
            [pairs scan:*self->snapshot folder:*self->folder cancelled:nil progress:nil];
            assert(!pairs.groups.count && pairs.skipped == 1);
            auto protectedFolder = fixture.parent_path() / "Bundle.app" / "Contents";
            fs::create_directories(protectedFolder);
            std::ofstream(protectedFolder / "One") << "same";
            std::ofstream(protectedFolder / "Two") << "same";
            Progress verifyProtected;
            auto insidePackage = spiral::scan(protectedFolder.string(), verifyProtected);
            assert(insidePackage->root.descendants == 2);
            [pairs scan:*insidePackage folder:insidePackage->root cancelled:nil progress:nil];
            assert(!pairs.groups.count && !pairs.compared && pairs.blockedReason.length);
            auto beforeMove = fixture.parent_path() / "Before Move";
            auto verifying = beforeMove / "Folder";
            fs::create_directories(verifying / "Nested");
            std::ofstream(verifying / "Nested" / "File") << "original";
            Progress verifyMove;
            auto indexed = spiral::scan(beforeMove.string(), verifyMove);
            assert(indexed->root.items.size() == 1);
            auto &entry = indexed->root.items.front();
            auto moved = fixture.parent_path() / "Renamed After Move";
            fs::rename(verifying, moved);
            assert(unchangedInTrash(*indexed, indexed->root, entry, moved.c_str(), nullptr));
            std::ofstream(moved / "Nested" / "File") << "changed later";
            assert(!unchangedInTrash(*indexed, indexed->root, entry, moved.c_str(), nullptr));
            [pairs scan:*self->snapshot
                   folder:*self->folder
                cancelled:^BOOL {
                    return YES;
                }
                 progress:nil];
            assert(!pairs.groups.count && !pairs.compared);
            fs::remove_all(fixture.parent_path());
            puts("AppKit tests passed");
            [NSApp terminate:self];
            break;
        }
        }
        ++stage;
    };
    [NSTimer scheduledTimerWithTimeInterval:.08 repeats:YES block:advance];
}
- (void)error:(NSString *)text {
    NSLog(@"Operation failed at %@: %@", native(fixture.string()), text);
    exit(1);
}
@end

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 1) {
            auto pattern = (fs::temp_directory_path() / "spiral-ui.XXXXXX").string();
            auto *dir = mkdtemp(pattern.data());
            assert(dir);
            fixture = fs::canonical(dir) / "Root";
            target = fixture / ("Example-" + fixture.parent_path().filename().string());
            fs::create_directories(target);
            std::ofstream(target / "Report.txt") << "hello";
            std::ofstream(fixture / "Notes.txt") << "notes";
        } else if (argc != 2 || std::string_view(argv[1]) != "--startup")
            return 2;
        [NSUserDefaults.standardUserDefaults setVolatileDomain:@{
            @"Logging" : @NO,
            @"LogicalSize" : @NO,
            @"NSApplicationCrashOnExceptions" : @YES
        }
                                                       forName:NSArgumentDomain];
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        TestApp *delegate = [TestApp new];
        app.delegate = delegate;
        [app run];
        (void)delegate.window;
    }
}
