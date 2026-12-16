#pragma once
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Quartz/Quartz.h>
#include "listing.hpp"
#include <algorithm>
#include <ctime>
#include <chrono>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

using namespace spiral;

inline NSString *native(const std::string &s) {
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:s.c_str() length:s.size()] ?: @"�";
}
inline NSString *sizeText(uint64_t n) {
    return [NSByteCountFormatter stringFromByteCount:n countStyle:NSByteCountFormatterCountStyleFile];
}
inline NSString *number(uint64_t n) {
    return [NSNumberFormatter localizedStringFromNumber:@(n) numberStyle:NSNumberFormatterDecimalStyle];
}
inline NSColor *rgb(unsigned c) {
    return [NSColor colorWithSRGBRed:((c >> 16) & 255) / 255.0
                               green:((c >> 8) & 255) / 255.0
                                blue:(c & 255) / 255.0
                               alpha:1];
}
inline NSString *share(uint64_t bytes, uint64_t total) {
    if (!total || !bytes) return @"0%";
    double pct = 100.0 * bytes / total;
    return pct < .1 ? @"<0.1%" : [NSString stringWithFormat:@"%.1f%%", pct];
}
inline NSImage *symbol(NSString *name) {
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
}
inline NSMenuItem *command(NSMenu *menu, NSString *title, SEL action, NSString *key, id target) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:key];
    item.target = target;
    return item;
}

@interface BrowserWindow : NSWindow <QLPreviewPanelDataSource>
@property NSURL *previewURL;
@end

@class App;
@interface MapView : NSView
@property(weak) App *app;
- (void)invalidateMap;
- (void)refreshDescription;
- (void)redrawEntry:(const Entry *)entry;
@end
@interface FileTable : NSTableView
@property(weak) App *app;
@end

@interface App : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSSearchFieldDelegate,
                           NSTableViewDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation> {
  @public
    std::shared_ptr<Scan> snapshot;
    const Directory *folder, *owner;
    const Entry *selection;
    Listing listing;
    const FileType *highlight;
    Overlay mode;
    int64_t colorTime;
}
@property BrowserWindow *window;
@property MapView *map;
@property FileTable *table;
@property NSSplitViewController *split;
@property NSButton *choose;
@property NSStackView *shortcuts;
@property NSTextField *empty;
@property NSProgressIndicator *spinner;
@property NSURL *rootURL;
@property NSMenu *overlays;
@property NSTimer *timer;
@property NSTimer *resultsTimer;
@property NSSearchField *search;
@property NSSegmentedControl *panels;
@property NSTextField *listSummary, *location, *detail;
@property NSView *status;
@property NSButton *cancel;
- (void)describe:(const Directory *)d entry:(const Entry *)e;
- (void)showContainer:(id)sender;
- (void)activateRow:(id)sender;
- (void)navigate:(const Directory *)d;
- (void)rebuildList;
- (void)find:(id)sender;
@property BOOL moving, syncing;
- (void)showFolder;
- (void)pick:(id)sender;
- (void)refresh:(id)sender;
- (void)panelChanged:(id)sender;
- (void)stop:(id)sender;
- (void)restore:(id)sender;
- (void)back:(id)sender;
- (void)forward:(id)sender;
- (void)applyPalette:(Overlay)next;
- (BOOL)enabled:(SEL)action;
- (void)start:(NSURL *)url;
- (void)selectOwner:(const Directory *)d entry:(const Entry *)e;
- (void)preview:(id)sender;
- (void)enter:(id)sender;
- (void)up:(id)sender;
- (void)trash:(id)sender;
- (void)reveal:(id)sender;
- (void)copyPath:(id)sender;
- (NSMenu *)contextMenu;
- (NSString *)tip:(const Directory *)d entry:(const Entry *)e;
@end

@interface UsageCell : NSTableCellView
@property double fraction;
@property NSColor *ink;
@property NSTextField *amount;
@end
