#pragma once
#import "storage/analyzer.hpp"

// The startup disk is scanned through its Data volume. Use the shorter
// Finder path only when the two names still identify the very same object.
inline NSURL *browserLocation(NSURL *url, NSString *identity) {
    static NSString *prefix = @"/System/Volumes/Data";
    if ([url.path hasPrefix:@"/System/Volumes/Data/"]) {
        NSURL *shorter =
            [NSURL fileURLWithPath:[url.path substringFromIndex:prefix.length] isDirectory:url.hasDirectoryPath];
        if ([identity isEqual:fileIdentity(shorter)]) return shorter;
    }
    return url;
}

struct TrashReceipt {
    NSURL *source = nil;
    NSURL *destination = nil;
    dev_t device = 0;
    ino_t inode = 0, parent = 0;
    NSString *restore() const;
};

@interface SPAnalyzer () {
    std::shared_ptr<Progress> _progress;
    std::shared_ptr<Progress> _report;
    std::vector<const Directory *> _back, _forward;
    dispatch_queue_t _scans;
    uint64_t _skipped;
    TrashReceipt _undo;
    Settings _settings;
    NSImageView *_logo;
    dispatch_queue_t _logQueue;
    std::atomic<bool> _logging;
    ViewState _resuming;
    NSMutableSet<NSString *> *_pendingFolders;
    Measure _measure;
    NSUInteger _selectionGeneration;
    SPNode *_selectionDetails;
}
- (void)record:(NSString *)event detail:(NSString *)detail;
- (void)error:(NSString *)message;
- (void)home:(id)sender;
- (void)disk:(id)sender;
- (void)fullRefresh:(id)sender;
- (void)volumeLeft:(NSNotification *)notification;
@end

@interface SPAnalyzer (Window)
- (void)buildWindow;
@end

@interface SPAnalyzer (InterfacePrivate)
- (void)menus;
- (void)sidebar:(id)sender;
- (void)overlay:(NSMenuItem *)sender;
@end

@interface SPAnalyzer (RowsPrivate)
- (void)reloadRows;
@end

@interface SPAnalyzer (Filters)
- (NSMenu *)filterMenu;
- (void)updateFilters;
- (void)applyFilter:(NSMenuItem *)sender;
- (void)saveFilter:(id)sender;
@end

@interface SPAnalyzer (ActionsPrivate)
- (void)root:(id)sender;
- (void)updatePreview;
@end

@interface SPAnalyzer (CleanupPrivate)
- (void)undoAction:(id)sender;
@end

@interface SPAnalyzer (Reports)
- (void)exportUsage:(id)sender;
- (void)compareUsage:(id)sender;
- (void)reportAt:(NSURL *)url compare:(BOOL)compare;
- (BOOL)reporting;
@end
