#pragma once
#import "files/changes.hpp"

@interface SPServerItem : NSObject
@property NSString *path;
@property(readonly) NSString *name;
@property uint64_t size;
@property uint32_t modified, mode, owner, group;
@property BOOL hasSize, hasDate, hasOwner;
@property(readonly) BOOL folder, regular;
@end

@interface SPServerFolder : NSObject
@property NSString *path;
@property NSString *selectedName;
@property NSArray<SPServerItem *> *items;
@end

// A session belongs to one serial worker. SSH handles authentication and the
// host key. No credentials or remote shell commands are passed through the UI.
@interface SPSFTP : NSObject
@property(readonly) NSURL *address;
@property(readonly) BOOL readOnly;
- (instancetype)initWithAddress:(NSURL *)address readOnly:(BOOL)readOnly;
- (instancetype)newSession;
- (SPServerFolder *)list:(NSString *)path progress:(NSProgress *)progress error:(NSError **)error;
- (SPServerFolder *)locate:(NSString *)path
                relativeTo:(NSString *)folder
                  progress:(NSProgress *)progress
                     error:(NSError **)error;
- (BOOL)createFolder:(NSString *)name in:(NSString *)path progress:(NSProgress *)progress error:(NSError **)error;
- (BOOL)rename:(SPServerItem *)item to:(NSString *)name progress:(NSProgress *)progress error:(NSError **)error;
- (void)disconnect;
@end

@interface SPServerTransfer : SPChange
@property(readonly) SPSFTP *session;
@property(readonly) NSString *directory;
@property(readonly) NSUInteger uploadCount;
@property(readonly) uint64_t uploadBytes;
- (BOOL)prepareUpload:(NSProgress *)progress error:(NSError **)error;
+ (instancetype)download:(SPServerItem *)item from:(SPSFTP *)session to:(NSURL *)target;
+ (instancetype)upload:(SPNode *)item to:(SPSFTP *)session directory:(NSString *)path;
@end
