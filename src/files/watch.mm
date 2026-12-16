#import "files/reader.hpp"
#include <fcntl.h>
#include <unistd.h>

@implementation SPFolderWatch {
    dispatch_source_t _source;
}

- (instancetype)initWithFolder:(NSURL *)folder changed:(dispatch_block_t)changed {
    return [self initWithFolder:folder ready:nil changed:changed];
}

- (instancetype)initWithFolder:(NSURL *)folder ready:(dispatch_block_t)ready changed:(dispatch_block_t)changed {
    if (!(self = [super init])) return nil;
    __weak SPFolderWatch *weak = self;
    // Opening a file descriptor can block when a network volume goes offline.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int fd = open(folder.fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
        dispatch_async(dispatch_get_main_queue(), ^{
            SPFolderWatch *watch = weak;
            if (!watch) {
                if (fd >= 0) close(fd);
                return;
            }
            if (fd >= 0)
                [watch observe:fd ready:ready changed:changed];
            else if (ready)
                ready();
        });
    });
    return self;
}

- (void)observe:(int)fd ready:(dispatch_block_t)ready changed:(dispatch_block_t)changed {
    constexpr auto events = DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_DELETE |
                            DISPATCH_VNODE_ATTRIB | DISPATCH_VNODE_REVOKE;
    _source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd, events, dispatch_get_main_queue());
    if (!_source) {
        close(fd);
        if (ready) ready();
        return;
    }
    __weak SPFolderWatch *weak = self;
    if (ready)
        dispatch_source_set_registration_handler(_source, ^{
            if (weak) ready();
        });
    dispatch_source_set_cancel_handler(_source, ^{
        close(fd);
    });
    dispatch_source_set_event_handler(_source, ^{
        if (weak) changed();
    });
    dispatch_resume(_source);
}

- (void)dealloc {
    if (_source) dispatch_source_cancel(_source);
}
@end
