#pragma once
#import "common.hpp"
#include "listing.hpp"
#include <algorithm>
#include <ctime>
#include <chrono>
#include <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>

using namespace spiral;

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
@interface SPAnalyzerWindow : NSWindow <QLPreviewPanelDataSource, QLPreviewPanelDelegate>
@property NSURL *previewURL;
@end

@class SPAnalyzer;
@interface SPMapView : NSView
@property(weak) SPAnalyzer *app;
@property(readonly) CGFloat zoom;
- (void)zoomBy:(CGFloat)factor at:(NSPoint)point;
- (void)panBy:(NSPoint)delta;
- (void)fitMap;
- (BOOL)zoomToSelection;
- (void)clearHover;
- (void)applyControls;
- (void)invalidateMap;
- (void)refreshDescription;
- (void)redrawEntry:(const Entry *)entry;
@end
@interface SPStorageTable : NSTableView
@property(weak) SPAnalyzer *app;
@end

@interface SPAnalyzer : NSObject <NSApplicationDelegate, NSWindowDelegate> {
  @public
    std::shared_ptr<Scan> snapshot;
    const Directory *folder, *owner;
    const Entry *selection;
    Listing listing;
    const FileType *highlight;
    Overlay mode;
    int64_t colorTime;
}
- (void)prepareWindow;
- (void)scanSelection:(NSPasteboard *)pasteboard userData:(NSString *)action error:(NSString **)error;
@property NSWindow *preferences;
@property NSWindowController *comparison;
@property NSMenu *diskMenu;
@property SPAnalyzerWindow *window;
@property SPMapView *map;
@property SPStorageTable *table;
@property NSSplitViewController *split;
@property NSButton *startup;
@property NSProgressIndicator *usage;
@property NSTextField *freeSpace, *scanCount, *scanDetail;
@property NSView *welcome, *busy;
@property NSTextField *empty;
@property NSProgressIndicator *scanProgress, *spinner;
@property NSURL *rootURL;
@property NSMenu *overlays;
@property NSTimer *timer;
@property NSTimer *resultsTimer;
@property NSSearchField *search;
@property NSSegmentedControl *panels;
@property NSTextField *listSummary, *location, *detail;
@property NSView *status;
@property NSStackView *zoomControls;
@property NSButton *zoomLevel;
@property NSButton *cancel, *stopVerification;
@property BOOL moving, syncing, refreshPending, detached;

- (void)refreshIfNeeded;
- (void)measure:(NSMenuItem *)sender;
- (void)showFolder;
- (void)pick:(id)sender;
- (void)refresh:(id)sender;
- (void)stop:(id)sender;
- (void)start:(NSURL *)url;
@end

@interface SPAnalyzer (Interface) <NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation>
- (NSMenu *)measureMenu;
- (void)applyPalette:(Overlay)next;
- (void)zoomMapIn:(id)sender;
- (void)zoomMapOut:(id)sender;
- (void)fitMap:(id)sender;
- (void)zoomSelection:(id)sender;
- (BOOL)enabled:(SEL)action;
@end

@interface SPAnalyzer (Rows) <NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate>
- (void)rebuildList;
- (void)find:(id)sender;
- (void)panelChanged:(id)sender;
@end

@interface SPAnalyzer (Review)
- (void)reviewDuplicates:(const Directory *)directory;
@end

@interface SPAnalyzer (Cleanup)
- (BOOL)canTrashSelection;
- (void)trash:(id)sender;
- (void)restore:(id)sender;
@end

@interface SPAnalyzer (Settings)
- (void)settings:(id)sender;
- (void)applyAppearance;
@end

@interface SPAnalyzer (Details)
- (void)getInfo:(id)sender;
@end

@interface SPAnalyzer (Actions)
- (void)describe:(const Directory *)d entry:(const Entry *)e;
- (void)showContainer:(id)sender;
- (void)activateRow:(id)sender;
- (void)navigate:(const Directory *)d;
- (void)back:(id)sender;
- (void)forward:(id)sender;
- (void)duplicates:(id)sender;
- (void)selectOwner:(const Directory *)d entry:(const Entry *)e;
- (void)preview:(id)sender;
- (void)enter:(id)sender;
- (void)up:(id)sender;
- (void)reveal:(id)sender;

- (void)copyPath:(id)sender;
- (NSMenu *)contextMenu;
- (void)resolveSelection:(void (^)(NSURL *))action;
- (void)copySelection:(id)sender;
- (NSString *)tip:(const Directory *)d entry:(const Entry *)e;
@end

@interface UsageCell : NSTableCellView
@property double fraction;
@property NSColor *ink;
@property NSTextField *amount;
@end
