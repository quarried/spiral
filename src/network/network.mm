#import "network/network.hpp"
#import <NetFS/NetFS.h>
#include <CommonCrypto/CommonDigest.h>
#include <arpa/inet.h>
#include <sys/mount.h>

static BOOL invalidCharacters(NSString *text) {
    return [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound ||
           [text rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound;
}

NSURL *serverAddress(NSString *entry) {
    if (![entry isKindOfClass:NSString.class] || entry.length > 65536 || invalidCharacters(entry)) return nil;
    NSString *value = [entry stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!value.length) return nil;
    if ([value hasPrefix:@"\\\\"]) value = [value stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    if ([value hasPrefix:@"//"]) value = [@"smb:" stringByAppendingString:value];
    if (![value containsString:@"://"]) {
        // A mistyped protocol such as "sftp:/host" must never become an SMB host.
        if ([value containsString:@":/"]) return nil;
        value = [@"smb://" stringByAppendingString:value];
    }
    if ([value containsString:@"\\"]) return nil;
    NSString *authority = [value substringFromIndex:NSMaxRange([value rangeOfString:@"://"])];
    NSRange slash = [authority rangeOfString:@"/"];
    if (slash.location != NSNotFound) authority = [authority substringToIndex:slash.location];
    if (!authority.length || [authority hasSuffix:@":"] || [authority containsString:@"%"]) return nil;
    value = [value stringByReplacingOccurrencesOfString:@" " withString:@"%20"];
    NSURLComponents *parts = [NSURLComponents componentsWithString:value];
    NSArray *schemes = @[ @"smb", @"nfs", @"afp", @"http", @"https", @"vnc", @"sftp" ];
    if ([parts.host containsString:@":"] || [parts.host containsString:@"["] || [parts.host containsString:@"]"]) {
        NSString *host = parts.host;
        if ([host hasPrefix:@"["] && [host hasSuffix:@"]"])
            host = [host substringWithRange:NSMakeRange(1, host.length - 2)];
        struct in6_addr address{};
        if (inet_pton(AF_INET6, host.UTF8String, &address) != 1) return nil;
    }
    BOOL sftp = [parts.scheme.lowercaseString isEqual:@"sftp"];
    if (sftp) {
        NSString *account = @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-";
        NSCharacterSet *hosts =
            [NSCharacterSet characterSetWithCharactersInString:[account stringByAppendingString:@":[]"]];
        if ([parts.host hasPrefix:@"-"] ||
            [parts.host rangeOfCharacterFromSet:hosts.invertedSet].location != NSNotFound)
            return nil;
        if (parts.user &&
            (!parts.user.length || [parts.user hasPrefix:@"-"] ||
             [parts.user
                 rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:account].invertedSet]
                     .location != NSNotFound))
            return nil;
    }
    if (!parts.host.length || ![schemes containsObject:parts.scheme.lowercaseString] || (!sftp && parts.user) ||
        parts.password || parts.query || parts.fragment ||
        (parts.port && (parts.port.integerValue < 1 || parts.port.integerValue > 65535)) ||
        [parts.host rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location !=
            NSNotFound ||
        [parts.host rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\@?#"]]
                .location != NSNotFound ||
        invalidCharacters(parts.host) || !parts.path || invalidCharacters(parts.path) ||
        [parts.path containsString:@"\\"] ||
        [parts.percentEncodedPath rangeOfString:@"%2f" options:NSCaseInsensitiveSearch].location != NSNotFound ||
        ([parts.scheme.lowercaseString isEqual:@"vnc"] && parts.path.length && ![parts.path isEqual:@"/"]))
        return nil;
    if ([parts.path.pathComponents containsObject:@".."] || [parts.path.pathComponents containsObject:@"."])
        return nil;
    parts.scheme = parts.scheme.lowercaseString;
    parts.host = parts.host.lowercaseString;
    return parts.URL;
}

// Keep previous HTTP favorites visible for editing, without sending a request.
BOOL serverConnectionAllowed(NSURL *address) {
    NSURL *url = serverAddress(address.absoluteString);
    return url && ![url.scheme isEqual:@"http"];
}

NSURL *publicAddress(NSURL *remount) {
    if (![remount isKindOfClass:NSURL.class] || remount.isFileURL) return nil;
    NSURLComponents *parts = [NSURLComponents componentsWithURL:remount resolvingAgainstBaseURL:NO];
    parts.user = nil;
    parts.password = nil;
    parts.query = nil;
    parts.fragment = nil;
    return serverAddress(parts.string);
}

static BOOL containsPath(NSString *mount, NSString *path) {
    return mount.length && path.isAbsolutePath &&
           ([path isEqual:mount] || [path hasPrefix:[mount stringByAppendingString:@"/"]]);
}

NSString *serverLocation(NSString *address, NSString *mount, NSString *path) {
    NSURL *url = serverAddress(address);
    if (!url || !containsPath(mount, path)) return nil;
    if (mount.length == path.length) return url.absoluteString;
    for (NSString *part in [[path substringFromIndex:mount.length + 1] pathComponents]) {
        if (![part length] || [part isEqual:@".."] || [part isEqual:@"."] || [part isEqual:@"/"]) return nil;
        url = [url URLByAppendingPathComponent:part isDirectory:NO];
    }
    return url.absoluteString;
}

NSArray<NSDictionary *> *volumeList() {
    NSArray *keys = @[
        NSURLVolumeIsLocalKey, NSURLVolumeIsReadOnlyKey, NSURLVolumeIsEjectableKey, NSURLVolumeLocalizedNameKey,
        NSURLVolumeURLForRemountingKey, NSURLVolumeIsRemovableKey
    ];
    NSMutableArray *volumes = [NSMutableArray new];
    for (NSURL *volume in
         [files() mountedVolumeURLsIncludingResourceValuesForKeys:keys
                                                          options:NSVolumeEnumerationSkipHiddenVolumes]) {
        if ([volume.path isEqual:@"/"]) continue;
        NSDictionary *properties = [volume resourceValuesForKeys:keys error:nil];
        BOOL remote = [properties[NSURLVolumeIsLocalKey] isEqual:@NO];
        BOOL ejectable = remote || [properties[NSURLVolumeIsRemovableKey] boolValue] ||
                         [properties[NSURLVolumeIsEjectableKey] boolValue];
        NSMutableDictionary *record = [@{
            @"title" : properties[NSURLVolumeLocalizedNameKey] ?: leaf(volume),
            @"path" : volume.path,
            @"icon" : remote ? @"network" : @"externaldrive",
            @"volume" : @YES,
            @"remote" : @(remote),
            @"ejectable" : @(ejectable),
            @"readOnly" : @([properties[NSURLVolumeIsReadOnlyKey] boolValue])
        } mutableCopy];
        NSURL *url = publicAddress(properties[NSURLVolumeURLForRemountingKey]);
        if (url) record[@"address"] = url.absoluteString;
        NSString *identity = directoryIdentity(volume);
        if (identity)
            record[@"identity"] = identity;
        else
            record[@"ejectable"] = @NO;
        [volumes addObject:record];
    }
    return volumes;
}

NSDictionary *volumeContaining(NSArray<NSDictionary *> *volumes, NSString *path) {
    NSDictionary *found = nil;
    for (NSDictionary *record in volumes) {
        NSString *mount = record[@"path"];
        if (containsPath(mount, path) && mount.length > [found[@"path"] length]) found = record;
    }
    return found;
}

// A path like /Volumes/Team can point at a different server tomorrow. Bind a
// saved pane to the actual mount without writing its account or URL to history.
// nil represents local storage. An empty stamp cannot authorize a restore.
NSData *shareStamp(NSString *path, const struct statfs *volumes, int count) {
    const char *name = path.fileSystemRepresentation;
    if (!name || name[0] != '/' || !volumes || count <= 0) return NSData.data;
    const struct statfs *best = nullptr;
    size_t prefix = 0;
    for (int i = 0; i < count; ++i) {
        const auto &v = volumes[i];
        size_t n = strnlen(v.f_mntonname, sizeof(v.f_mntonname));
        if (n <= prefix || strncmp(name, v.f_mntonname, n) || (n > 1 && name[n] && name[n] != '/')) continue;
        best = &v;
        prefix = n;
    }
    if (!best) return NSData.data;
    if (best->f_flags & MNT_LOCAL) return nil;
    if (!best->f_mntfromname[0]) return NSData.data;
    CC_SHA256_CTX digest;
    CC_SHA256_Init(&digest);
    auto add = [&](const auto &field) {
        CC_SHA256_Update(&digest, field, strnlen(field, sizeof(field)));
        CC_SHA256_Update(&digest, "", 1);
    };
    add(best->f_mntonname);
    add(best->f_mntfromname);
    add(best->f_fstypename);
    CC_SHA256_Update(&digest, &best->f_fsid, sizeof(best->f_fsid));
    CC_SHA256_Update(&digest, &best->f_owner, sizeof(best->f_owner));
    uint32_t mode = best->f_flags & MNT_RDONLY;
    CC_SHA256_Update(&digest, &mode, sizeof(mode));
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &digest);
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

NSData *currentShareStamp(NSString *path) {
    struct statfs *volumes = nullptr;
    int count = getmntinfo_r_np(&volumes, MNT_NOWAIT);
    NSData *stamp = shareStamp(path, volumes, count);
    free(volumes);
    return stamp;
}

BOOL sameShare(NSData *saved, NSData *current) {
    return (!saved && !current) || (current.length && [current isEqual:saved]);
}

static NSDictionary *serverRecord(NSURL *url, BOOL readOnly, BOOL guest) {
    return @{
        @"address" : url.absoluteString,
        @"readOnly" : @(readOnly),
        @"guest" : @(guest && ![url.scheme isEqual:@"sftp"])
    };
}

NSArray<NSDictionary *> *savedServers(NSString *key) {
    NSMutableArray *records = [NSMutableArray new];
    for (id item in [prefs() arrayForKey:key]) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSURL *address = serverAddress(item[@"address"]);
        if (!address) continue;
        [records addObject:serverRecord(address, item[@"readOnly"] ? [item[@"readOnly"] boolValue] : YES,
                                        [item[@"guest"] boolValue])];
    }
    return records;
}

void saveServer(NSString *key, NSURL *address, BOOL readOnly, BOOL guest, BOOL remove) {
    if (![key isEqual:@"Servers"] && ![key isEqual:@"RecentServers"]) return;
    NSURL *url = serverAddress(address.absoluteString);
    if (!url || (!remove && !serverConnectionAllowed(url))) return;
    if (!remove && [key isEqual:@"RecentServers"] && ![prefs() boolForKey:@"RememberServers"]) return;
    NSMutableArray *all = [NSMutableArray new];
    if (!remove) [all addObject:serverRecord(url, readOnly, guest)];
    for (NSDictionary *item in savedServers(key)) {
        if ([item[@"address"] isEqual:url.absoluteString]) continue;
        if ([key isEqual:@"RecentServers"] && all.count == 15) break;
        [all addObject:item];
    }
    [prefs() setObject:all forKey:key];
}

static NSError *mountFailure(int code) {
    NSString *message;
    switch (code) {
    case -128:
    case ECANCELED:
        message = @"Connection cancelled.";
        break;
    case EEXIST:
    case EBUSY:
        message = @"The share is already mounted. Check Locations in the sidebar.";
        break;
    case EACCES:
    case EPERM:
        message = @"The server didn’t allow access. Check your account or share permissions.";
        break;
    case EROFS:
        message = @"The mounted share is writable. Disconnect it before requesting read-only access.";
        break;
    case ESTALE:
        message = @"The mounted share changed. Check Locations and reconnect.";
        break;
    case ENETUNREACH:
    case ETIMEDOUT:
    case EHOSTUNREACH:
    case ECONNREFUSED:
        message = @"The server didn’t respond. Check the address and your network or VPN.";
        break;
    case ENOENT:
    case -6003:
    case -5998:
        message = @"No share was found at this address.";
        break;
    case -6004:
        message = @"This server doesn’t accept guest connections.";
        break;
    default:
        message = [NSError errorWithDomain:code > 0 ? NSPOSIXErrorDomain : NSOSStatusErrorDomain
                                      code:code
                                  userInfo:nil]
                      .localizedDescription;
    }
    return [NSError errorWithDomain:@"Spiral.Mount" code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

static BOOL validMountPath(NSString *path) {
    return [path isKindOfClass:NSString.class] && path.isAbsolutePath && ![path isEqual:@"/"] &&
           !invalidCharacters(path) && ![path.pathComponents containsObject:@".."] &&
           ![path.pathComponents containsObject:@"."];
}

static int checkShare(NSString *path, BOOL readOnly) {
    struct statfs info{};
    if (!validMountPath(path) || statfs(path.fileSystemRepresentation, &info) || (info.f_flags & MNT_LOCAL))
        return ESTALE;
    return readOnly && !(info.f_flags & MNT_RDONLY) ? EROFS : 0;
}

typedef void (^SPMountReply)(int code, NSArray<NSString *> *paths);
static dispatch_block_t mountShare(NSURL *url, BOOL readOnly, BOOL guest, SPMountReply reply) {
    NSMutableDictionary *openOptions =
        [@{(__bridge NSString *)kNAUIOptionKey : (__bridge NSString *)kNAUIOptionAllowUI} mutableCopy];
    if (guest) {
        openOptions[(__bridge NSString *)kNetFSUseGuestKey] = @YES;
        openOptions[(__bridge NSString *)kNetFSForceNewSessionKey] = @YES;
    }
    NSMutableDictionary *mountOptions = [@{(__bridge NSString *)kNetFSSoftMountKey : @YES} mutableCopy];
    if (readOnly) mountOptions[(__bridge NSString *)kNetFSMountFlagsKey] = @(MNT_RDONLY);
    AsyncRequestID request = nullptr;
    __block BOOL completed = NO;
    int code = NetFSMountURLAsync(
        (__bridge CFURLRef)url, nullptr, nullptr, nullptr, (__bridge CFMutableDictionaryRef)openOptions,
        (__bridge CFMutableDictionaryRef)mountOptions, &request, dispatch_get_main_queue(),
        ^(int status, AsyncRequestID, CFArrayRef mountpoints) {
            completed = YES;
            NSArray *paths = [(__bridge NSArray *)mountpoints copy];
            if (status != 0) {
                reply(status, paths);
                return;
            }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                for (NSString *path in paths) {
                    if (int issue = checkShare(path, readOnly)) {
                        reply(issue, nil);
                        return;
                    }
                }
                reply(0, paths);
            });
        });
    if (code) {
        reply(code, nil);
        return nil;
    }
    return ^{
        if (!completed && request) NetFSMountURLCancel(request);
    };
}

@implementation SPMountRequest {
    dispatch_block_t _stop;
    NSUInteger _generation;
}
- (void)start:(NSURL *)address readOnly:(BOOL)readOnly guest:(BOOL)guest completion:(SPMountCompletion)completion {
    [self cancel];
    NSURL *url = serverAddress(address.absoluteString);
    if (!serverConnectionAllowed(url) || [url.scheme isEqual:@"vnc"] || [url.scheme isEqual:@"sftp"]) {
        completion(nil, mountFailure(EINVAL));
        return;
    }
    _connecting = YES;
    NSUInteger generation = _generation;
    __weak SPMountRequest *weak = self;
    SPMountReply reply = ^(int code, NSArray<NSString *> *paths) {
        dispatch_async(dispatch_get_main_queue(), ^{
            SPMountRequest *current = weak;
            if (!current || generation != current->_generation || !current.connecting) return;
            current->_stop = nil;
            current->_connecting = NO;
            NSMutableOrderedSet *urls = [NSMutableOrderedSet new];
            for (id path in paths)
                if (validMountPath(path)) [urls addObject:directoryURL(path)];
            NSError *problem = code ? mountFailure(code) : urls.count ? nil : mountFailure(ENOENT);
            completion(problem ? @[] : urls.array, problem);
        });
    };
    // An old sidebar record alone cannot establish the identity or the access
    // mode of whatever is mounted at this path today.
    if (!guest) {
        for (NSDictionary *record in self.volumes) {
            if (![record[@"address"] isEqual:url.absoluteString] || ![record[@"remote"] boolValue]) continue;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSString *path = record[@"path"];
                int issue = checkShare(path, readOnly);
                if (!issue) {
                    NSURL *location = directoryURL(path);
                    NSURL *current = nil;
                    if (![record[@"identity"] isEqual:directoryIdentity(location)] ||
                        ![location getResourceValue:&current forKey:NSURLVolumeURLForRemountingKey error:nil] ||
                        ![url isEqual:publicAddress(current)])
                        issue = ESTALE;
                }
                reply(issue, issue ? nil : @[ path ]);
            });
            return;
        }
    }
    _stop = mountShare(url, readOnly, guest, reply);
}
- (void)cancel {
    ++_generation;
    _connecting = NO;
    if (_stop) _stop();
    _stop = nil;
}
- (void)dealloc {
    [self cancel];
}
@end
