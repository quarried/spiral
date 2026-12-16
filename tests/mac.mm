#import "mac.hpp"
#include <cassert>
#include <filesystem>
#include <fstream>

namespace fs = std::filesystem;
static fs::path fixture;
static fs::path target;

@interface TestApp : App
@end

@implementation TestApp
- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [super applicationDidFinishLaunching:note];
    NSURL *root = [NSURL fileURLWithPath:native(fixture.string()) isDirectory:YES];
    [self start:root];
    [self start:root];
    [self stop:nil];
    __block int stage = 0;
    __block unsigned ticks = 0;
    void (^advance)(NSTimer *) = ^(NSTimer *) {
        if (++ticks > 240) {
            NSLog(@"Timeout at stage %d", stage);
            exit(1);
        }
        switch (stage) {
        case 0:
            if (!self.cancel.hidden) return;
            assert(!self->snapshot && !self.timer);
            [self start:root];
            break;
        case 1:
            if (!self->snapshot) return;
            assert(self->folder->descendants == 3);
            assert(self.overlays.numberOfItems == std::size(palettes));
            assert(self.map.superview == self.status.superview);
            assert(!NSIntersectsRect(self.map.frame, self.status.frame));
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
        case 2:
            if (self->listing.busy()) return;
            assert(self->listing.size() == 1 && self->listing.type(0)->count == 1);
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            assert(self->highlight);
            [self activateRow:self.table];
            break;
        case 3:
            if (self->listing.busy()) return;
            assert(self->listing.size() == 1);
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
            assert(self->selection);
            [self activateRow:self.table];
            assert(self->folder->parent && self->selection);
            [self refresh:nil];
            break;
        case 4:
            if (!self->snapshot) return;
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
            if (self.moving || self.window.attachedSheet) return;
            assert(!fs::exists(target));
            assert(self->folder->descendants == 1);
            assert([self enabled:@selector(restore:)]);
            [self restore:nil];
            break;
        case 9:
            if (self.moving || !self->snapshot || self.window.attachedSheet) return;
            assert(fs::exists(target / "Report.txt") && self->folder->descendants == 3);
            fs::remove_all(fixture);
            puts("AppKit tests passed");
            [NSApp terminate:self];
            break;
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

int main(int argc, char **) {
    @autoreleasepool {
        if (argc != 1) return 2;
        auto pattern = (fs::temp_directory_path() / "spiral-ui.XXXXXX").string();
        auto *dir = mkdtemp(pattern.data());
        assert(dir);
        fixture = fs::canonical(dir);
        target = fixture / ("Example-" + fixture.filename().string());
        fs::create_directory(target);
        std::ofstream(target / "Report.txt") << "hello";
        std::ofstream(fixture / "Notes.txt") << "notes";
        [NSUserDefaults.standardUserDefaults setVolatileDomain:@{@"Logging" : @NO} forName:NSArgumentDomain];
        NSApplication *app = NSApplication.sharedApplication;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        TestApp *delegate = [TestApp new];
        app.delegate = delegate;
        [app run];
        (void)delegate.window;
    }
}
