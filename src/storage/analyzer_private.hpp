#pragma once
#import "storage/analyzer.hpp"

// The startup disk is scanned through its Data volume. Use the shorter
// Finder path only when the two names still identify the very same object.
inline NSURL *finderLocation(NSURL *url, NSString *identity) {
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

struct History {
    ViewState view;
    NSString *query;
    NSInteger panel;
};

@interface SPAnalyzer () {
    std::shared_ptr<Progress> _progress;
    std::shared_ptr<Progress> _report;
    std::shared_ptr<Progress> _verification;
    NSProgress *_duplicateReview;
    NSString *_previousSubtitle;
    std::vector<History> _back, _forward;
    dispatch_queue_t _scans;
    std::vector<std::vector<TrashReceipt>> _undo;
    Settings _settings;
    NSURL *_incoming;
    dispatch_queue_t _logQueue;
    std::atomic<bool> _logging;
    ViewState _resuming;
    NSMutableSet<NSString *> *_pendingFolders;
    NSMutableSet<NSString *> *_departedVolumes;
    Measure _measure;
    NSUInteger _selectionGeneration;
    NSUInteger _openGeneration;
    BOOL _openingPreview;
}
- (void)record:(NSString *)event detail:(NSString *)detail;
- (void)error:(NSString *)message;
- (void)home:(id)sender;
- (void)disk:(id)sender;
- (void)fullRefresh:(id)sender;
- (void)showProgress:(const Progress &)progress;
- (dispatch_queue_t)scanQueue;
- (void)volumeLeft:(NSNotification *)notification;
@end

@interface SPAnalyzer (Window)
- (void)buildWindow;
- (void)showWelcome:(BOOL)visible;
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
- (void)closePreview;
@end

@class SPDuplicateFile;
@interface SPAnalyzer (CleanupPrivate)
- (void)undoAction:(id)sender;
- (void)trashDuplicates:(NSArray<SPDuplicateFile *> *)items keeping:(NSArray<SPDuplicateFile *> *)keepers;
@end

@interface SPAnalyzer (Reports)
- (void)exportUsage:(id)sender;
- (void)compareUsage:(id)sender;
- (void)reportAt:(NSURL *)url compare:(BOOL)compare;
- (BOOL)reporting;
@end
