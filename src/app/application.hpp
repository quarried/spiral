#pragma once
#import "common.hpp"
#import "files/batches.hpp"
#include <initializer_list>

@class SPPane, SPWorkspace, SPNode, SPChange, SPBatch, SPActivityController, SPAnalyzer, SPShelfController;

@interface SPApplication : NSObject <NSApplicationDelegate>
@property NSWindow *preferences;
@property NSMutableSet<NSWindowController *> *information, *utilities;
@property NSMutableArray<SPWorkspace *> *windows;
@property NSArray<NSDictionary *> *volumes;
@property NSUInteger volumeGeneration;
@property NSMutableSet<NSString *> *ejecting;
@property SPWorkspace *current;
@property SPAnalyzer *analyzer;
@property NSMenu *browserMenu, *diskMenu;
@property NSMutableArray<SPNode *> *shelf;
@property SPShelfController *shelfController;
@property NSMutableArray *closed;
@property BOOL cut;
@property NSInteger cutCount;
@property NSPasteboard *fileBoard;
@property NSArray<SPNode *> *clipboard;
@property(readonly) SPTransferQueue *transfers;
@property SPActivityController *activityController;
@property SPBatch *transferIssue;
@property NSString *activity;
- (SPWorkspace *)open:(NSURL *)url tab:(BOOL)tab state:(NSDictionary *)state;
- (void)close:(SPWorkspace *)window;
- (void)prepareAnalyzer;
- (void)scan:(NSURL *)url;
- (void)execute:(NSString *)key;
- (void)invoke:(id)sender;
- (void)sync;
- (void)reloadSidebars;
@end
inline SPApplication *spiralApp() {
    return (SPApplication *)NSApp.delegate;
}

@interface SPCommand : NSObject
@property(readonly, copy) NSString *title, *icon, *shortcut, *hint;
@end

SPCommand *specFor(NSString *key);
BOOL enabledCommand(NSString *key, SPWorkspace *host);
inline BOOL commandIn(NSString *key, std::initializer_list<NSString *> commands) {
    for (NSString *candidate : commands)
        if ([key isEqualToString:candidate]) return YES;
    return NO;
}
BOOL editingText();

@interface SPApplication (Services)
- (void)registerServices;
@end

@interface SPApplication (Shelf)
- (void)showShelf;
- (void)refreshShelf;
- (void)collectItems:(NSArray<SPNode *> *)items;
@end

@interface SPApplication (Sessions)
- (NSArray<NSDictionary *> *)sessionGroups;
- (void)saveSession;
- (void)restoreSession:(NSArray<NSDictionary *> *)groups;
- (void)saveWorkspace;
- (void)loadWorkspace;
@end

@interface SPApplication (StorageReview)
- (void)reviewDuplicates:(NSURL *)folder hidden:(BOOL)hidden parent:(NSWindow *)parent;
@end

@interface SPApplication (Menus) <NSMenuItemValidation>
- (NSMenu *)mainMenu;
- (NSMenu *)applicationMenu;
- (void)useMenu:(NSMenu *)menu;
- (NSMenu *)menuWithKeys:(NSArray *)keys;
@end

@interface SPApplication (Volumes)
- (void)refreshVolumes;
- (void)ejectVolume:(NSDictionary *)volume host:(SPWorkspace *)host;
@end

@interface SPApplication (AppChoices)
- (NSArray *)appChoiceRows;
@end

@interface SPApplication (Preferences)
- (void)settings;
- (void)settingsSection:(NSString *)name;
- (void)applyAppearance;
@end

@interface SPApplication (Palette)
- (void)palette;
@end

@interface SPApplication (Reconciliation)
- (void)reconcile:(NSArray<SPChange *> *)changes owner:(SPWorkspace *)owner;
- (void)reconcileBrowser:(NSArray<SPChange *> *)changes owner:(SPWorkspace *)owner;
@end

@interface SPApplication (Operations)
- (void)showTransfers;
- (void)reviewPutBack:(NSArray<SPChange *> *)changes inWindow:(NSWindow *)window;
- (void)controlTransfer:(NSString *)action;
- (void)submit:(NSArray<SPChange *> *)changes title:(NSString *)title;
- (void)submitStep:(SPHistoryStep *)step;
- (void)progressChanged;
@end
