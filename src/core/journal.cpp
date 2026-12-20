#include "journal.hpp"
#include <mutex>
#include <string_view>
#include <unordered_set>
#include <CoreServices/CoreServices.h>

namespace spiral {
struct Journal::Impl {
    std::mutex mutex;
    bool valid = false;
    bool started = false;
    FSEventStreamRef stream = nullptr;
    dispatch_queue_t queue = nullptr;
    std::unordered_set<std::string> dirty;
    const std::string root;

    bool isRoot(const std::string &path) const {
        constexpr std::string_view data = "/System/Volumes/Data";
        return path == root ||
               (root.compare(0, data.size(), data) == 0 &&
                ((root.size() == data.size() && path == "/") ||
                 (root.size() > data.size() && root[data.size()] == '/' && path == root.c_str() + data.size())));
    }
    static void events(ConstFSEventStreamRef, void *ptr, size_t n, void *paths,
                       const FSEventStreamEventFlags flags[], const FSEventStreamEventId[]) {
        auto &self = *static_cast<Impl *>(ptr);
        std::lock_guard lock(self.mutex);
        try {
            for (size_t i = 0; i < n && self.valid; ++i) {
                if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                                kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)) {
                    self.valid = false;
                    break;
                }
                std::string path = static_cast<char **>(paths)[i];
                auto slash = path.rfind('/');
                if (path.empty() || path.front() != '/') {
                    self.valid = false;
                    break;
                }
                const bool root = self.isRoot(path);
                // Directory events can change access or replace descendants while
                // leaving the entry in its parent listing otherwise unchanged.
                if (root || flags[i] == kFSEventStreamEventFlagNone ||
                    (flags[i] & kFSEventStreamEventFlagItemIsDir))
                    self.dirty.insert(root ? self.root : path);
                if (!root) self.dirty.insert(path.substr(0, slash ? slash : 1));
                if (self.dirty.size() > 4096) self.valid = false;
            }
        } catch (...) {
            self.valid = false;
        }
        if (!self.valid) self.dirty.clear();
    }
    explicit Impl(const std::string &root) : root(root) {
        auto path = CFStringCreateWithFileSystemRepresentation(nullptr, root.c_str());
        if (!path) return;
        const void *element = path;
        auto paths = CFArrayCreate(nullptr, &element, 1, &kCFTypeArrayCallBacks);
        if (!paths) {
            CFRelease(path);
            return;
        }
        FSEventStreamContext ctx{0, this, nullptr, nullptr, nullptr};
        stream = FSEventStreamCreate(nullptr, events, &ctx, paths, kFSEventStreamEventIdSinceNow, .01,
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
};
Journal::Journal(const std::string &root) : impl(std::make_unique<Impl>(root)) {}
Journal::~Journal() = default;
bool Journal::drain(std::vector<std::string> &paths) {
    if (impl->started) FSEventStreamFlushSync(impl->stream);
    std::lock_guard lock(impl->mutex);
    if (!impl->valid) return false;
    paths.assign(impl->dirty.begin(), impl->dirty.end());
    impl->dirty.clear();
    return impl->valid;
}
} // namespace spiral
