#include "journal.hpp"
#include <mutex>
#include <unordered_set>
#ifdef __APPLE__
#include <CoreServices/CoreServices.h>
#else
#include <sys/inotify.h>
#include <sys/statfs.h>
#include <sys/vfs.h>
#include <linux/magic.h>
#include <unistd.h>
#include <unordered_map>
#include <cerrno>
#endif

namespace spiral {
struct Journal::Impl {
    std::mutex mutex;
    bool valid = false;
#ifdef __APPLE__
    bool started = false;
    FSEventStreamRef stream = nullptr;
    dispatch_queue_t queue = nullptr;
    std::unordered_set<std::string> dirty;
    static void events(ConstFSEventStreamRef, void *ptr, size_t n, void *paths,
                       const FSEventStreamEventFlags flags[], const FSEventStreamEventId[]) {
        auto &self = *static_cast<Impl *>(ptr);
        std::lock_guard lock(self.mutex);
        for (size_t i = 0; i < n; ++i) {
            if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                            kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount))
                self.valid = false;
            if (!self.valid) return;
            std::string path = static_cast<char **>(paths)[i];
            auto slash = path.rfind('/');
            if (slash == path.npos) {
                self.valid = false;
                return;
            }
            self.dirty.insert(path.substr(0, slash ? slash : 1));
            if (self.dirty.size() > 4096) {
                self.valid = false;
                return;
            }
        }
    }
    explicit Impl(const std::string &root) {
        auto path = CFStringCreateWithFileSystemRepresentation(nullptr, root.c_str());
        if (!path) return;
        const void *element = path;
        auto paths = CFArrayCreate(nullptr, &element, 1, &kCFTypeArrayCallBacks);
        FSEventStreamContext ctx{0, this, nullptr, nullptr, nullptr};
        stream = FSEventStreamCreate(nullptr, events, &ctx, paths, kFSEventStreamEventIdSinceNow, .08,
                                     kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot |
                                         kFSEventStreamCreateFlagNoDefer);
        CFRelease(paths);
        CFRelease(path);
        if (stream) {
            queue = dispatch_queue_create("io.spiral.changes", DISPATCH_QUEUE_SERIAL);
            FSEventStreamSetDispatchQueue(stream, queue);
            {
                std::lock_guard lock(mutex);
                valid = true;
            }
            started = FSEventStreamStart(stream);
            if (!started) {
                std::lock_guard lock(mutex);
                valid = false;
            }
        }
    }
    ~Impl() {
        if (stream) {
            if (started) FSEventStreamStop(stream);
            FSEventStreamInvalidate(stream);
            dispatch_sync_f(queue, nullptr, [](void *) {});
            FSEventStreamRelease(stream);
            dispatch_release(queue);
        }
    }
#else
    int fd;
    std::unordered_map<int, std::string> directories;
    explicit Impl(const std::string &root) : fd(inotify_init1(IN_CLOEXEC | IN_NONBLOCK)) {
        struct statfs fs;
        // Restrict reuse to local filesystems with reliable inotify events.
        if (fd >= 0 && statfs(root.c_str(), &fs) == 0) {
            switch (static_cast<unsigned long>(fs.f_type)) {
            case EXT4_SUPER_MAGIC:
            case BTRFS_SUPER_MAGIC:
            case XFS_SUPER_MAGIC:
            case TMPFS_MAGIC:
            case OVERLAYFS_SUPER_MAGIC:
            case F2FS_SUPER_MAGIC:
                valid = true;
            }
        }
    }
    void disable() {
        valid = false;
        if (fd >= 0) close(fd);
        fd = -1;
        directories.clear();
        directories.rehash(0);
    }
    ~Impl() {
        if (fd >= 0) close(fd);
    }
#endif
};
Journal::Journal(const std::string &root) : impl(std::make_unique<Impl>(root)) {}
Journal::~Journal() = default;
void Journal::observe(const std::string &path) {
#ifdef __linux__
    std::lock_guard lock(impl->mutex);
    if (!impl->valid) return;
    int wd = inotify_add_watch(impl->fd, path.c_str(),
                               IN_ONLYDIR | IN_DONT_FOLLOW | IN_CREATE | IN_DELETE | IN_MOVED_FROM | IN_MOVED_TO |
                                   IN_ATTRIB | IN_MODIFY | IN_DELETE_SELF | IN_MOVE_SELF);
    if (wd < 0) {
        impl->disable();
        return;
    }
    auto [it, added] = impl->directories.try_emplace(wd, path);
    if (!added && it->second != path) impl->disable();
#else
    (void)path;
#endif
}
bool Journal::drain(std::vector<std::string> &paths) {
#ifdef __APPLE__
    if (impl->started) FSEventStreamFlushSync(impl->stream);
    std::lock_guard lock(impl->mutex);
    paths.assign(impl->dirty.begin(), impl->dirty.end());
    impl->dirty.clear();
#else
    std::lock_guard lock(impl->mutex);
    std::unordered_set<std::string> dirty;
    alignas(inotify_event) char buffer[64 * 1024];
    size_t consumed = 0;
    while (impl->valid) {
        ssize_t size = read(impl->fd, buffer, sizeof buffer);
        if (size < 0 && errno == EINTR) continue;
        if (size < 0 && errno == EAGAIN) break;
        if (size <= 0) {
            impl->valid = false;
            break;
        }
        consumed += size;
        if (consumed > 4 * 1024 * 1024) {
            impl->valid = false;
            break;
        }
        for (ssize_t i = 0; i < size;) {
            auto *e = reinterpret_cast<const inotify_event *>(buffer + i);
            i += sizeof(*e) + e->len;
            if (e->mask & (IN_Q_OVERFLOW | IN_UNMOUNT | IN_MOVE_SELF)) {
                impl->valid = false;
                break;
            }
            auto it = impl->directories.find(e->wd);
            if (it == impl->directories.end()) {
                impl->valid = false;
                break;
            }
            if (e->mask & IN_IGNORED)
                impl->directories.erase(it);
            else
                dirty.insert(it->second);
        }
        if (dirty.size() > 4096) impl->valid = false;
    }
    if (!impl->valid)
        impl->disable();
    else
        paths.assign(dirty.begin(), dirty.end());
#endif
    return impl->valid;
}
} // namespace spiral
