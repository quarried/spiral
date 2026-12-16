#import "network/network.hpp"
#import "network/sftp_io.hpp"
#import "files/staging.hpp"
#import <CoreServices/CoreServices.h>
#include <algorithm>
#include <chrono>
#include <fcntl.h>
#include <unistd.h>

@implementation SPServerItem
- (NSString *)name {
    return self.path.lastPathComponent;
}
- (BOOL)folder {
    return S_ISDIR(self.mode);
}
- (BOOL)regular {
    return S_ISREG(self.mode);
}
@end
@implementation SPServerFolder
@end

using namespace sftp;
namespace {
NSString *join(NSString *parent, NSString *name) {
    if (![parent hasPrefix:@"/"] || !validName(name)) fail(@"Choose a single name without a slash.", EINVAL);
    return [parent stringByAppendingPathComponent:name];
}

NSString *realPath(Channel &channel, NSString *input) {
    Packet response = channel.request(RealPath, Packet().path(input.length ? input : @"."), Name);
    if (response.integer() != 1) fail(@"The server didn’t provide a folder location.");
    NSString *path = response.text();
    if (![path hasPrefix:@"/"] || [path lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 32768 ||
        [path.pathComponents containsObject:@".."] || [path.pathComponents containsObject:@"."])
        fail(@"The server path is invalid.");
    return path;
}

SPServerFolder *listing(Channel &channel, NSString *path, size_t *treeBudget = nullptr) {
    auto handle = channel.request(OpenDir, Packet().path(path), ReplyHandle).handle();
    NSMutableArray *items = [NSMutableArray new];
    // A server may keep sending batches indefinitely. Bound both the input
    // and the expanded paths held in memory until this folder is displayed.
    constexpr size_t limit = 128 * 1024 * 1024;
    size_t budget = treeBudget ? std::min(limit, *treeBudget) : limit;
    size_t remaining = budget;
    for (;;) {
        @autoreleasepool {
            channel.check();
            auto reply = channel.request(ReadDir, Packet().string(handle));
            if (reply.type == Status && reply.status == 1) break;
            reply.expect(Name);
            Packet &packet = reply.payload;
            if (packet.bytes.size() > remaining) fail(@"This server folder is too large to list safely.", EFBIG);
            remaining -= packet.bytes.size();
            uint32_t count = packet.integer();
            if (!count) fail(@"The server returned an empty directory response.");
            while (count--) {
                NSString *name = packet.text();
                packet.string();
                SPServerItem *item = [SPServerItem new];
                packet.attributes(item);
                if ([name isEqual:@"."] || [name isEqual:@".."]) continue;
                item.path = join(path, name);
                size_t cost = 128 + item.path.length * sizeof(unichar);
                if (cost > remaining) fail(@"This server folder is too large to list safely.", EFBIG);
                remaining -= cost;
                [items addObject:item];
            }
        }
    }
    channel.okay(Close, Packet().string(handle));
    if (treeBudget) *treeBudget -= budget - remaining;
    SPServerFolder *folder = [SPServerFolder new];
    folder.path = path;
    folder.items = items;
    return folder;
}

SPServerItem *attributes(Channel &channel, NSString *path, const std::string *handle = nullptr) {
    auto reply =
        handle ? channel.request(FStat, Packet().string(*handle)) : channel.request(LStat, Packet().path(path));
    if (!handle && reply.type == Status && reply.status == 2) return nil;
    reply.expect(Attrs);
    SPServerItem *item = [SPServerItem new];
    item.path = path;
    reply.payload.attributes(item);
    return item;
}
void unused(Channel &channel, NSString *path) {
    if (attributes(channel, path))
        fail([@"An item already exists on the server. " stringByAppendingString:path], EEXIST);
}
void checkDirectory(Channel &channel, NSString *path) {
    // Browser paths have already been resolved. Do not follow a new redirect
    // when a queued operation opens a separate SSH session.
    if (!attributes(channel, path).folder || ![realPath(channel, path) isEqual:path])
        fail(@"The server folder changed. Reopen the folder and try again.", ESTALE);
}
void verify(SPServerItem *expected, SPServerItem *now) {
    if (!now || (now.mode & S_IFMT) != (expected.mode & S_IFMT) ||
        (expected.hasDate && (!now.hasDate || expected.modified != now.modified)) ||
        (expected.regular && (!expected.hasSize || !now.hasSize || expected.size != now.size)))
        fail([@"The server item changed. Refresh and try again. " stringByAppendingString:expected.path], ESTALE);
}
void writable(SPSFTP *session) {
    if (session.readOnly) fail(@"This connection is read only.", EROFS);
}
void makeFolder(Channel &channel, NSString *path) {
    channel.okay(MkDir, Packet().path(path).integer(4).integer(0700));
}
struct Descriptor {
    int fd;
    explicit Descriptor(int value) : fd(value) {
        if (fd < 0) throw Failure{posixError(errno)};
    }
    ~Descriptor() {
        if (fd >= 0) close(fd);
    }
    void finish() {
        auto file = fd;
        fd = -1;
        if (close(file) < 0) throw Failure{posixError(errno)};
    }
};

// Freeze the set of names and versions before the upload is approved. Never
// enumerate a folder a second time to decide what to send.
struct UploadPart {
    NSString *relative;
    FileVersion version;
    bool directory;
    bool matches(NSURL *url) const {
        struct stat st{};
        return !lstat(url.fileSystemRepresentation, &st) && version.matches(st);
    }
};
struct UploadPlan {
    std::vector<UploadPart> parts;
    uint64_t bytes = 0;
    dev_t device = 0;

    void collect(SPNode *item, NSString *relative, NSProgress *progress, unsigned depth = 0) {
        if (progress.cancelled) throw Failure{posixError(ECANCELED)};
        if (depth > 128) fail(@"Too many nested folders.", ENAMETOOLONG);
        struct stat st{};
        if (lstat(item.url.fileSystemRepresentation, &st) ||
            ![item.identity isEqual:identityFor(st.st_dev, st.st_ino, st.st_mode)])
            fail(@"The local item changed. Choose it again.", ESTALE);
        if (!depth) device = st.st_dev;
        if (item.unavailable || item.link || item.alias || item.mount || st.st_dev != device ||
            (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode)))
            fail([@"Can’t upload links, volumes, unavailable or special items. "
                     stringByAppendingString:item.url.path],
                 ENOTSUP);
        parts.push_back({relative, FileVersion(st), bool(S_ISDIR(st.st_mode))});
        if (S_ISREG(st.st_mode)) {
            if (st.st_size < 0 || uint64_t(st.st_size) > UINT64_MAX - bytes)
                fail(@"This upload is too large.", EFBIG);
            bytes += st.st_size;
            return;
        }
        NSMutableArray *children = [NSMutableArray new];
        DirectoryResult dir = readDirectory(
            item.url, NO, YES, [NSMutableDictionary new],
            ^BOOL(SPNode *child) {
                [children addObject:child];
                return YES;
            },
            ^BOOL {
                return progress.cancelled;
            });
        if (progress.cancelled) throw Failure{posixError(ECANCELED)};
        if (dir.error || dir.skipped) throw Failure{dir.error ?: posixError(EACCES)};
        for (SPNode *child in children) {
            @autoreleasepool {
                if (!validName(child.name)) throw Failure{posixError(EINVAL)};
                collect(child, [relative stringByAppendingPathComponent:child.name], progress, depth + 1);
            }
        }
        struct stat after{};
        if (lstat(item.url.fileSystemRepresentation, &after) || !sameVersion(st, after))
            throw Failure{posixError(ESTALE)};
    }

    void validate(SPChange *change) const {
        if (parts.empty() ||
            ![change.sourceParentIdentity isEqual:directoryIdentity(change.source.URLByDeletingLastPathComponent)])
            throw Failure{posixError(ESTALE)};
        for (const auto &part : parts) {
            @autoreleasepool {
                if (!awaitTransfer(change.progress)) throw Failure{posixError(ECANCELED)};
                NSURL *url = part.relative.length ? childURL(change.source, part.relative) : change.source;
                if (!part.matches(url))
                    fail([@"The upload source changed. Choose it again. " stringByAppendingString:url.path],
                         ESTALE);
            }
        }
    }
};

using Clock = std::chrono::steady_clock;
enum class Direction { Download, Upload, Verify };
struct Transfer {
    SPServerTransfer *change;
    Channel &channel;
    Clock::time_point last{};
    NSMutableArray<NSString *> *staged = [NSMutableArray new];
    NSMutableSet<NSString *> *directories = [NSMutableSet new];
    size_t treeBudget = 256 * 1024 * 1024;

    void update(NSString *path, uint64_t count, uint64_t total) {
        auto now = Clock::now();
        if (change.report && (now - last >= std::chrono::milliseconds(80) || count == total)) {
            change.report(path, count, total);
            last = now;
        }
    }

    // Keep several requests in flight without buffering an entire remote file.
    // The server may deliver the replies in any order.
    void stream(int fd, const std::string &handle, NSString *name, uint64_t size, Direction direction,
                const FileVersion *approved = nullptr) {
        bool upload = direction == Direction::Upload;
        if (size > INT64_MAX) fail(@"This item is too large to transfer.", EFBIG);
        constexpr uint32_t chunk = 32768, window = 16;
        struct Range {
            uint32_t id;
            uint64_t offset;
            uint32_t length;
        };
        std::vector<Range> pending, shortReads;
        std::vector<char> data(chunk);
        uint64_t offset = 0, done = 0;
        while (offset < size || !shortReads.empty()) {
            channel.check();
            if (approved) {
                struct stat current{};
                if (fstat(fd, &current) || !approved->matches(current))
                    fail(@"The upload source changed. Choose it again.", ESTALE);
            }
            while (pending.size() < window && (offset < size || !shortReads.empty())) {
                Range span{};
                if (!shortReads.empty()) {
                    span = shortReads.back();
                    shortReads.pop_back();
                } else {
                    span.offset = offset;
                    span.length = std::min<uint64_t>(chunk, size - offset);
                    offset += span.length;
                }
                Packet request;
                request.string(handle).offset(span.offset);
                if (upload) {
                    ssize_t got = pread(fd, data.data(), span.length, span.offset);
                    if (got != span.length) throw Failure{posixError(got < 0 ? errno : ESTALE)};
                    span.id = channel.send(Write, request.string({data.data(), span.length}));
                } else
                    span.id = channel.send(Read, request.integer(span.length));
                pending.push_back(span);
            }
            bool mismatch = false;
            while (!pending.empty()) {
                auto reply = channel.receive();
                auto it = std::find_if(pending.begin(), pending.end(),
                                       [&](const auto &part) { return part.id == reply.id; });
                if (it == pending.end()) fail(@"Unexpected transfer response.", EPROTO);
                reply.expect(upload ? Status : Data);
                if (!upload) {
                    auto bytes = reply.payload.string();
                    if (bytes.empty() || bytes.size() > it->length) fail(@"Unexpected data length.", EPROTO);
                    if (direction == Direction::Download) {
                        ssize_t written = pwrite(fd, bytes.data(), bytes.size(), it->offset);
                        if (written != ssize_t(bytes.size())) throw Failure{posixError(written < 0 ? errno : EIO)};
                    }
                    if (direction == Direction::Verify || change.verify) {
                        ssize_t count = pread(fd, data.data(), bytes.size(), it->offset);
                        if (count != ssize_t(bytes.size()) || memcmp(data.data(), bytes.data(), bytes.size()))
                            mismatch = true;
                    }
                    if (bytes.size() < it->length)
                        shortReads.push_back({0, it->offset + bytes.size(), it->length - uint32_t(bytes.size())});
                    done += bytes.size();
                } else
                    done += it->length;
                pending.erase(it);
            }
            // Drain the current window first so cleanup can still use the channel.
            if (mismatch)
                fail(@"The transferred bytes do not match the original. The new file was not published.");
            if (direction != Direction::Verify) update(name, done, size);
        }
        channel.check();
    }

    void download(SPServerItem *item, NSURL *local, unsigned depth = 0) {
        channel.check();
        if (depth > 128) fail(@"Too many nested folders.", ENAMETOOLONG);
        verify(item, attributes(channel, item.path));
        if (item.folder) {
            if (mkdir(local.fileSystemRepresentation, 0700)) throw Failure{posixError(errno)};
            for (SPServerItem *child in listing(channel, item.path, &treeBudget).items) {
                @autoreleasepool {
                    download(child, childURL(local, child.name), depth + 1);
                }
            }
        } else if (item.regular) {
            if (!item.hasSize || item.size > INT64_MAX)
                fail(@"The server didn’t provide a valid file size.", EFBIG);
            if (int issue = stagingSpace(local.URLByDeletingLastPathComponent, item.size))
                throw Failure{posixError(issue)};
            Descriptor file(
                open(local.fileSystemRepresentation, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600));
            auto handle =
                channel.request(Open, Packet().path(item.path).integer(1).integer(0), ReplyHandle).handle();
            verify(item, attributes(channel, item.path, &handle));
            stream(file.fd, handle, item.path, item.size, Direction::Download);
            verify(item, attributes(channel, item.path, &handle));
            channel.okay(Close, Packet().string(handle));
            if (fsync(file.fd)) throw Failure{posixError(errno)};
            file.finish();
        } else
            fail([@"Links and special files can’t be downloaded. " stringByAppendingString:item.path], ENOTSUP);
        verify(item, attributes(channel, item.path));
        if (item.hasDate) {
            timespec dates[] = {{0, UTIME_NOW}, {time_t(item.modified), 0}};
            if (utimensat(AT_FDCWD, local.fileSystemRepresentation, dates, AT_SYMLINK_NOFOLLOW))
                throw Failure{posixError(errno)};
        }
        NSError *problem = nil;
        NSDictionary *properties = @{
            (__bridge NSString *)kLSQuarantineTypeKey : (__bridge NSString *)kLSQuarantineTypeOtherDownload,
            (__bridge NSString *)kLSQuarantineAgentNameKey : @"Spiral"
        };
        if (![local setResourceValue:properties forKey:NSURLQuarantinePropertiesKey error:&problem])
            throw Failure{problem ?: posixError(ENOTSUP)};
    }

    void upload(const UploadPart &part, NSString *stage) {
        channel.check();
        NSURL *url = part.relative.length ? childURL(change.source, part.relative) : change.source;
        NSString *remote = part.relative.length ? [stage stringByAppendingPathComponent:part.relative] : stage;
        if (!part.matches(url)) throw Failure{posixError(ESTALE)};
        if (part.directory) {
            makeFolder(channel, remote);
            [staged addObject:remote];
            [directories addObject:remote];
        } else {
            Descriptor file(open(url.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK));
            struct stat st{};
            if (fstat(file.fd, &st) || !part.version.matches(st)) throw Failure{posixError(ESTALE)};
            uint32_t writeNew = 2 | 8 | 32 | (change.verify ? 1 : 0);
            auto handle =
                channel
                    .request(Open, Packet().path(remote).integer(writeNew).integer(4).integer(0600), ReplyHandle)
                    .handle();
            [staged addObject:remote];
            stream(file.fd, handle, url.path, st.st_size, Direction::Upload, &part.version);
            if (change.verify) stream(file.fd, handle, url.path, st.st_size, Direction::Verify);
            SPServerItem *uploaded = attributes(channel, remote, &handle);
            if (!uploaded.regular || !uploaded.hasSize || uploaded.size != uint64_t(st.st_size))
                fail(@"Couldn’t verify the uploaded size.");
            channel.okay(Close, Packet().string(handle));
        }
        if (!part.matches(url)) throw Failure{posixError(ESTALE)};
    }

    void discardUpload() {
        if (!channel.usable || !staged.count) return;
        checkDirectory(channel, change.directory);
        for (NSString *path in staged.reverseObjectEnumerator)
            channel.okay([directories containsObject:path] ? RmDir : Remove, Packet().path(path));
    }
};
}

@interface SPSFTP ()
- (BOOL)run:(NSProgress *)progress error:(NSError **)error action:(void (^)(Channel &))action;
- (NSTask *)transport;
@end

@implementation SPSFTP {
    Channel _channel;
}
- (instancetype)initWithAddress:(NSURL *)address readOnly:(BOOL)readOnly {
    if (!(self = [super init])) return nil;
    _address = serverAddress(address.absoluteString);
    if (![_address.scheme isEqual:@"sftp"]) return nil;
    _readOnly = readOnly;
    return self;
}
- (instancetype)newSession {
    return [[[self class] alloc] initWithAddress:self.address readOnly:self.readOnly];
}
- (NSTask *)transport {
    NSTask *ssh = [NSTask new];
    ssh.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ssh"];
    // Use the system policy and the explicit address. Personal shell profiles,
    // interactive prompts and shared SSH sessions don't belong in a file transfer.
    NSMutableArray *args = [@[
        @"-F", @"/etc/ssh/ssh_config", @"-T", @"-oBatchMode=yes", @"-oStrictHostKeyChecking=yes",
        @"-oUpdateHostKeys=no", @"-oVerifyHostKeyDNS=no", @"-oPreferredAuthentications=publickey",
        @"-oConnectTimeout=15", @"-oConnectionAttempts=1", @"-oServerAliveInterval=15", @"-oServerAliveCountMax=2",
        @"-oControlPath=none", @"-oClearAllForwardings=yes", @"-oForwardAgent=no", @"-oForwardX11=no",
        @"-oPermitLocalCommand=no"
    ] mutableCopy];
    if (self.address.port) [args addObjectsFromArray:@[ @"-p", self.address.port.stringValue ]];
    if (self.address.user.length) [args addObjectsFromArray:@[ @"-l", self.address.user ]];
    NSString *host = [self.address.host
        stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]];
    [args addObjectsFromArray:@[ @"-s", @"--", host, @"sftp" ]];
    ssh.arguments = args;
    return ssh;
}
- (BOOL)run:(NSProgress *)progress error:(NSError **)error action:(void (^)(Channel &))action {
    try {
        if (!_channel.task.running) _channel.close();
        _channel.progress = progress;
        _channel.check();
        if (!_channel.usable) _channel.open([self transport]);
        _channel.check();
        action(_channel);
        _channel.progress = nil;
        return YES;
    } catch (const Failure &failure) {
        if (error) *error = failure.error;
    } catch (const std::exception &failure) {
        if (error)
            *error = [NSError errorWithDomain:@"SFTP"
                                         code:EIO
                                     userInfo:@{NSLocalizedDescriptionKey : @(failure.what())}];
    }
    _channel.close();
    return NO;
}
- (void)disconnect {
    _channel.close();
}
- (SPServerFolder *)list:(NSString *)path progress:(NSProgress *)progress error:(NSError **)error {
    return [self locate:path relativeTo:nil progress:progress error:error];
}
- (SPServerFolder *)locate:(NSString *)text
                relativeTo:(NSString *)base
                  progress:(NSProgress *)progress
                     error:(NSError **)error {
    __block SPServerFolder *folder = nil;
    BOOL ok = [self run:progress
                  error:error
                 action:^(Channel &channel) {
                     NSString *path = text;
                     if (base) {
                         if ([text containsString:@"://"]) {
                             NSURL *url = serverAddress(text);
                             NSURL *current = self.address;
                             if (![url.scheme isEqual:@"sftp"] || ![url.host isEqual:current.host] ||
                                 ![(url.user ?: @"") isEqual:(current.user ?: @"")] ||
                                 ![(url.port ?: @22) isEqual:(current.port ?: @22)])
                                 fail(@"Use Connect to Server to open a different server or account.", EINVAL);
                             path = url.path;
                         } else if ([text isEqual:@"~"])
                             path = nil;
                         else if ([text hasPrefix:@"~/"])
                             path = [text substringFromIndex:2];
                         else if (![text hasPrefix:@"/"])
                             path = [base stringByAppendingPathComponent:text];
                     }
                     NSString *resolved = realPath(channel, path);
                     NSString *selection = nil;
                     if (base) {
                         SPServerItem *target = attributes(channel, resolved);
                         if (!target) fail(@"This path could not be found on the server.", ENOENT);
                         if (target.mode && !target.folder) {
                             selection = target.name;
                             resolved = resolved.stringByDeletingLastPathComponent;
                         }
                     }
                     folder = listing(channel, resolved);
                     folder.selectedName = selection;
                     folder.items = [folder.items
                         sortedArrayUsingComparator:^NSComparisonResult(SPServerItem *a, SPServerItem *b) {
                             return a.folder != b.folder ? a.folder ? NSOrderedAscending : NSOrderedDescending
                                                         : [a.name localizedStandardCompare:b.name];
                         }];
                 }];
    return ok ? folder : nil;
}
- (BOOL)createFolder:(NSString *)name in:(NSString *)path progress:(NSProgress *)progress error:(NSError **)error {
    if (self.readOnly) {
        if (error) *error = posixError(EROFS);
        return NO;
    }
    return [self run:progress
               error:error
              action:^(Channel &channel) {
                  writable(self);
                  checkDirectory(channel, path);
                  channel.check();
                  makeFolder(channel, join(path, name));
              }];
}
- (BOOL)rename:(SPServerItem *)item to:(NSString *)name progress:(NSProgress *)progress error:(NSError **)error {
    if (self.readOnly) {
        if (error) *error = posixError(EROFS);
        return NO;
    }
    return [self run:progress
               error:error
              action:^(Channel &channel) {
                  writable(self);
                  NSString *target = join(item.path.stringByDeletingLastPathComponent, name);
                  checkDirectory(channel, item.path.stringByDeletingLastPathComponent);
                  verify(item, attributes(channel, item.path));
                  unused(channel, target);
                  channel.check();
                  channel.okay(Rename, Packet().path(item.path).path(target));
              }];
}
@end
@interface SPServerTransfer ()
@property(readwrite) SPSFTP *session;
@property SPNode *local;
@property SPServerItem *remote;
@property(readwrite) NSString *directory;
@end

@implementation SPServerTransfer {
    UploadPlan _upload;
}
- (NSUInteger)uploadCount {
    return _upload.parts.size();
}
- (uint64_t)uploadBytes {
    return _upload.bytes;
}
- (BOOL)prepareUpload:(NSProgress *)progress error:(NSError **)error {
    try {
        writable(self.session);
        if (!self.local || !self.session || !self.directory.isAbsolutePath ||
            ![self.sourceRevision isEqual:fileRevision(self.source)] ||
            ![self.sourceParentIdentity isEqual:directoryIdentity(self.source.URLByDeletingLastPathComponent)])
            throw Failure{posixError(ESTALE)};
        if (_upload.parts.empty()) {
            UploadPlan plan;
            plan.collect(self.local, @"", progress);
            _upload = std::move(plan);
        }
        return YES;
    } catch (const Failure &failure) {
        if (error) *error = failure.error;
    } catch (const std::exception &) {
        if (error) *error = posixError(ENOMEM);
    }
    return NO;
}
+ (instancetype)download:(SPServerItem *)item from:(SPSFTP *)session to:(NSURL *)target {
    SPServerTransfer *change = [self action:SPCopy node:nil to:target];
    change.session = session;
    change.remote = item;
    return change;
}
+ (instancetype)upload:(SPNode *)item to:(SPSFTP *)session directory:(NSString *)path {
    SPServerTransfer *change = [self action:SPCopy node:item to:nil];
    change.session = session;
    change.local = item;
    change.directory = path;
    change.sourceRevision = fileRevision(item.url);
    return change;
}
- (BOOL)expectsUndo {
    return self.remote != nil;
}
- (SPChange *)perform:(NSError **)error {
    self.needsReview = NO;
    self.output = nil;
    if (!self.session || (!self.local && !self.remote)) {
        if (error) *error = posixError(EINVAL);
        return nil;
    }
    if (self.local) {
        if (![self prepareUpload:self.progress error:error]) return nil;
        try {
            _upload.validate(self);
        } catch (const Failure &failure) {
            if (error) *error = failure.error;
            return nil;
        }
        [self.session
               run:self.progress
             error:error
            action:^(Channel &channel) {
                writable(self.session);
                checkDirectory(channel, self.directory);
                NSString *target = join(self.directory, self.local.name);
                NSString *stage =
                    join(self.directory, [NSString stringWithFormat:@".spiral-%@.upload", NSUUID.UUID.UUIDString]);
                unused(channel, target);
                Transfer transfer{self, channel};
                try {
                    for (const auto &part : self->_upload.parts) {
                        @autoreleasepool {
                            transfer.upload(part, stage);
                        }
                    }
                    channel.check();
                    self->_upload.validate(self);
                    checkDirectory(channel, self.directory);
                    unused(channel, target);
                    channel.check();
                    channel.okay(Rename, Packet().path(stage).path(target));
                    self->_upload = {};
                } catch (const Failure &failure) {
                    if (failure.error.code == EPROTO) channel.usable = false;
                    try {
                        transfer.discardUpload();
                    } catch (const Failure &) {
                        channel.usable = false;
                    }
                    if (!channel.usable) {
                        self.needsReview = YES;
                        self->_upload = {};
                        fail([NSString
                                 stringWithFormat:@"%@ Check %@ and the temporary upload at %@ before retrying.",
                                                  failure.error.localizedDescription, target, stage],
                             failure.error.code);
                    }
                    throw;
                }
            }];
        return nil;
    }
    NSURL *target = self.destination;
    if (!target.isFileURL ||
        ![self.parentIdentity isEqual:directoryIdentity(target.URLByDeletingLastPathComponent)] ||
        !validName(leaf(target)) || fileIdentity(target)) {
        if (error) *error = posixError(EEXIST);
        return nil;
    }
    StagingDirectory stage(target, error);
    NSURL *temporary = stage.url();
    if (!temporary) return nil;
    NSURL *incoming = childURL(temporary, @"Download");
    const auto *area = &stage;
    BOOL ok = [self.session
           run:self.progress
         error:error
        action:^(Channel &channel) {
            Transfer transfer{self, channel};
            checkDirectory(channel, self.remote.path.stringByDeletingLastPathComponent);
            transfer.download(self.remote, incoming);
            channel.check();
            if (!area->current()) throw Failure{posixError(ESTALE)};
            NSError *problem = nil;
            if (![self recordIncoming:incoming error:&problem]) throw Failure{problem};
            channel.check();
            if (!area->current() ||
                ![self.parentIdentity isEqual:directoryIdentity(target.URLByDeletingLastPathComponent)])
                throw Failure{posixError(ESTALE)};
            if (renamex_np(incoming.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_EXCL))
                throw Failure{posixError(errno)};
        }];
    if (!ok) return nil;
    self.output = [SPNode read:target];
    if (!self.output) return nil;
    return [self undoCreation:self.output];
}
@end
