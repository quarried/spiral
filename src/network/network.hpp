#pragma once
#import "files/paths.hpp"

NSURL *serverAddress(NSString *entry);
BOOL serverConnectionAllowed(NSURL *address);
NSURL *publicAddress(NSURL *remount);
NSString *serverLocation(NSString *address, NSString *mount, NSString *path);
NSArray<NSDictionary *> *volumeList();
NSDictionary *volumeContaining(NSArray<NSDictionary *> *volumes, NSString *path);
struct statfs;
NSData *shareStamp(NSString *path, const struct statfs *volumes, int count);
NSData *currentShareStamp(NSString *path);
BOOL sameShare(NSData *saved, NSData *current);
NSArray<NSDictionary *> *savedServers(NSString *key);
void saveServer(NSString *key, NSURL *address, BOOL readOnly, BOOL guest, BOOL remove);

typedef void (^SPMountCompletion)(NSArray<NSURL *> *mounts, NSError *problem);

@interface SPMountRequest : NSObject
@property(copy) NSArray<NSDictionary *> *volumes;
@property(readonly) BOOL connecting;
- (void)start:(NSURL *)address readOnly:(BOOL)readOnly guest:(BOOL)guest completion:(SPMountCompletion)completion;
- (void)cancel;
@end
