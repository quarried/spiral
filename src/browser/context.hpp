#pragma once
#import "browser/workspace.hpp"

// A menu outlives the click that created it. Keep its files and destination
// separate from the live selection, including in the other pane of a split.
@interface SPFileContext : NSObject <NSMenuDelegate>
@property(weak, readonly) SPPane *pane;
@property(readonly, copy) NSArray<SPNode *> *items;
@property(readonly) NSURL *directory;
@property(readonly) NSURL *target;
@property(readonly) BOOL selection, contextual;
@property(weak) NSWindow *inspectionWindow, *previewWindow;
@property(weak) SPAnalyzer *analyzer;
@property(copy) BOOL (^checkTarget)(void);
+ (instancetype)selection:(SPPane *)pane;
+ (instancetype)items:(NSArray<SPNode *> *)items directory:(NSURL *)directory pane:(SPPane *)pane;
+ (instancetype)folder:(NSURL *)folder pane:(SPPane *)pane;
- (NSMenu *)menu;
- (void)perform:(NSMenuItem *)sender;
- (void)invokeKey:(NSString *)key;
@end

@interface SPFileContext (Services) <NSServicesMenuRequestor>
@end

BOOL writeClipboard(NSString *key, NSArray<SPNode *> *items, NSURL *directory);
BOOL enabledForFiles(NSString *key, SPPane *pane, NSArray<SPNode *> *items, NSURL *directory,
                     const SPSelectionTraits *traits = nullptr);
NSMenuItem *addCommand(NSMenu *menu, NSString *key, SEL action, id target);
void updateCommandState(NSMenuItem *item, SPPane *pane);
NSMenuItem *addSubmenu(NSMenu *parent, NSString *title, NSString *icon, NSMenu *submenu);
NSMenuItem *addAction(NSMenu *menu, NSString *key, NSString *title, NSString *icon, SEL action, id target);
NSColor *tagColor(NSString *tag);
NSImage *tagSymbol(NSString *tag);
BOOL contextKey(NSEvent *event);
void showMenu(NSMenu *menu, NSView *view, NSRect selection);

@protocol SPFileCommandSource
- (SPFileContext *)commandContext;
@end
SPFileContext *focusedContext(NSString *key);
BOOL isItemCommand(NSString *key);
