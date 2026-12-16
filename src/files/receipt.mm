#import "files/receipt.hpp"
#import "files/staging.hpp"
#include <memory>

@interface SPDropReceipt ()
@property NSURL *folder;
@property NSString *identity;
- (const StagingDirectory *)area;
@end

@interface SPReceivedFile : SPChange
@property SPDropReceipt *receipt;
@property NSURL *incoming;
@property NSString *revision;
@end

@implementation SPDropReceipt {
    std::unique_ptr<StagingDirectory> _area;
}
- (instancetype)initForFolder:(NSURL *)folder error:(NSError **)error {
    if (!(self = [super init])) return nil;
    _folder = folder;
    _identity = folder.isFileURL ? directoryIdentity(folder) : nil;
    if (!_identity) {
        if (error) *error = posixError(ENOTDIR);
        return nil;
    }
    _area = std::make_unique<StagingDirectory>(childURL(folder, @"incoming"), error, true);
    if (!_area->url()) return nil;
    if (![_identity isEqual:directoryIdentity(folder)]) {
        if (error) *error = posixError(ESTALE);
        return nil;
    }
    return self;
}
- (NSURL *)url {
    return _area->url();
}
- (const StagingDirectory *)area {
    return _area.get();
}
- (SPChange *)receive:(NSURL *)file error:(NSError **)error {
    NSString *name = leaf(file);
    if (!file.isFileURL || !validName(name) || !_area->current() ||
        ![directoryIdentity(self.url) isEqual:directoryIdentity(file.URLByDeletingLastPathComponent)] ||
        ![_identity isEqual:directoryIdentity(_folder)]) {
        if (error) *error = posixError(ESTALE);
        return nil;
    }
    NSURL *incoming = childURL(self.url, name);
    struct stat st{};
    if (lstat(incoming.fileSystemRepresentation, &st) || (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode)) ||
        ![fileIdentity(incoming) isEqual:fileIdentity(file)]) {
        if (error) *error = posixError(ENOTSUP);
        return nil;
    }
    SPReceivedFile *change = [SPReceivedFile action:SPCopy node:nil to:childURL(_folder, name)];
    change.receipt = self;
    change.incoming = incoming;
    change.parentIdentity = _identity;
    change.revision = fileRevision(incoming);
    return change;
}
- (void)dealloc {
    // A failed provider may leave a large, incomplete folder. Do not walk it
    // when the last reference to the transfer is released on the main thread.
    if (_area && NSThread.isMainThread) {
        StagingDirectory *pending = _area.release();
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            delete pending;
        });
    }
}
@end

@implementation SPReceivedFile
- (SPChange *)perform:(NSError **)error {
    NSURL *folder = self.receipt.folder;
    if (!self.receipt.area->current() || ![self.parentIdentity isEqual:directoryIdentity(folder)] ||
        ![self.revision isEqual:fileRevision(self.incoming)]) {
        if (error) *error = posixError(ESTALE);
        return nil;
    }
    NSString *name = nextName(folder, leaf(self.incoming), [NSMutableSet new]);
    if (!name) {
        if (error) *error = posixError(EEXIST);
        return nil;
    }
    self.destination = childURL(folder, name);
    if (![self publish:self.incoming from:self.receipt.area error:error]) return nil;
    self.output = [SPNode read:self.destination];
    return self.output ? [self undoCreation:self.output] : nil;
}
@end
