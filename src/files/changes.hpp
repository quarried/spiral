#pragma once
#import "files/contents.hpp"

BOOL awaitTransfer(NSProgress *progress);
typedef NS_ENUM(NSInteger, SPAction) {
    SPCopy,
    SPMove,
    SPTrash,
    SPFolder,
    SPFile,
    SPAlias,
    SPLink,
    SPTags,
    SPAttribute,
    SPArchive,
    SPExtract,
    SPExport
};

@class SPDocument;
class StagingDirectory;
@interface SPChange : NSObject
@property(readonly) BOOL expectsUndo;
@property SPAction action;
@property NSProgress *progress;
@property(copy) void (^report)(NSString *, uint64_t, uint64_t);
@property BOOL stream, verify, copiedInsteadOfMoved;
@property BOOL needsReview;
@property NSURL *pairedCopy;
@property NSString *replaceRevision, *warning;
@property NSURL *keepURL;
@property NSString *sourceRevision, *keepRevision;
@property NSData *childrenRevision;
@property BOOL requiresEmpty;
@property SPChange *restoreReplaced, *restoreSource;
@property BOOL restoringTrash;
@property SPNode *output;
@property NSURL *source, *destination;
@property NSString *identity, *parentIdentity, *sourceParentIdentity;
@property NSFileAttributeKey attribute;
@property NSNumber *attributeValue, *expectedAttribute;
@property NSArray<NSString *> *tags, *expectedTags;
@property NSString *addTag, *removeTag;
@property NSArray<SPNode *> *archiveItems;
@property NSString *archiveFormat, *archiveMember;
@property BOOL portableArchive;
@property SPDocument *document;
+ (instancetype)action:(SPAction)action node:(SPNode *)item to:(NSURL *)target;
- (BOOL)publish:(NSURL *)incoming from:(const StagingDirectory *)area error:(NSError **)error;
- (BOOL)recordIncoming:(NSURL *)item error:(NSError **)error;
- (SPChange *)undoCreation:(SPNode *)node;
- (SPChange *)perform:(NSError **)error;
@end
