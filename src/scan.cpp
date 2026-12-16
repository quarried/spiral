#include "spiral.hpp"
#include "journal.hpp"
#include <algorithm>
#include <cerrno>
#include <condition_variable>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <mutex>
#include <limits>
#include <stdexcept>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <string_view>
#ifdef __linux__
#include <linux/stat.h>
#include <sys/syscall.h>
#endif
#include <unistd.h>
#ifdef __APPLE__
#include <sys/attr.h>
#include <sys/vnode.h>
#endif

namespace spiral {
namespace {
void measureVolume(Scan &s) {
    struct statvfs volume{};
    if (statvfs(s.path.c_str(), &volume) == 0) {
        s.capacity = uint64_t(volume.f_blocks) * volume.f_frsize;
        s.available = uint64_t(volume.f_bavail) * volume.f_frsize;
    }
}

struct DirectoryHandle {
    int fd;
    DIR *stream = nullptr;
    ~DirectoryHandle() {
        if (stream)
            closedir(stream);
        else if (fd >= 0)
            close(fd);
    }
};
struct Job {
    Directory *dir;
    std::string path;
};
uint32_t timestamp(int64_t seconds) {
    return seconds > 0 && seconds <= UINT32_MAX ? uint32_t(seconds) : 0;
}

uint64_t mountID(int fd, const char *name, int flags) {
#if defined(__linux__) && defined(STATX_MNT_ID) && defined(SYS_statx)
    struct statx st{};
    int result;
    do {
        result = syscall(SYS_statx, fd, name, flags, STATX_MNT_ID, &st);
    } while (result < 0 && errno == EINTR);
    if (result == 0 && (st.stx_mask & STATX_MNT_ID)) return st.stx_mnt_id;
#else
    (void)fd;
    (void)name;
    (void)flags;
#endif
    return 0;
}
struct Workers {
    Progress &progress;
    uint64_t device, mount;
    Journal &journal;
    std::mutex mutex;
    std::atomic<bool> failed{false};
    bool stopped() const { return failed || progress.cancel; }
    std::condition_variable ready;
    std::vector<Job> queue;
    size_t outstanding = 1;
    std::vector<Directory *> linkedDirs;
    std::string rootError;
    std::exception_ptr failure;
    Workers(Progress &p, Scan &s)
        : progress(p), device(s.device), mount(mountID(AT_FDCWD, s.path.c_str(), AT_SYMLINK_NOFOLLOW)),
          journal(*s.journal) {}

    void append(Directory &dir, const char *name, uint64_t inode, bool folder, uint64_t bytes, int64_t accessed,
                int64_t modified, uint64_t links, bool regular) {
        const size_t length = std::strlen(name) + 1;
        if (dir.names.size() > std::numeric_limits<uint32_t>::max() - length)
            throw std::length_error("More than 4 GiB of filenames in one directory.");
        auto &e = dir.items.emplace_back();
        if (dir.items.size() % 4096 == 0) progress.entries.fetch_add(4096, std::memory_order_relaxed);
        e.bytes = bytes;
        e.inode = inode;
        e.linked = !folder && links > 1;
        if (e.linked) {
            e.linkCount = std::min<uint64_t>(links, UINT16_MAX);
            dir.hasLinks = true;
        }
        e.regular = regular;
        e.accessed = timestamp(accessed);
        e.modified = timestamp(modified);
        e.nameOffset = dir.names.size();
        dir.names.insert(dir.names.end(), name, name + length);
        if (folder) {
            e.folder = std::make_unique<Directory>();
            e.folder->parent = &dir;
            e.folder->nameOffset = e.nameOffset;
            e.folder->inode = inode;
        }
    }
    void statEntry(int fd, Directory &dir, const char *name) {
#if defined(__linux__) && defined(STATX_MNT_ID) && defined(SYS_statx)
        if (mount) {
            struct statx info{};
            int result;
            do {
                result =
                    syscall(SYS_statx, fd, name, AT_SYMLINK_NOFOLLOW, STATX_BASIC_STATS | STATX_MNT_ID, &info);
            } while (result < 0 && errno == EINTR);
            if (result < 0 || !(info.stx_mask & STATX_MNT_ID)) {
                ++progress.skipped;
                return;
            }
            if (info.stx_mnt_id != mount) return;
            constexpr unsigned required = STATX_TYPE | STATX_BLOCKS | STATX_INO | STATX_NLINK;
            if ((info.stx_mask & required) == required) {
                bool folder = S_ISDIR(info.stx_mode);
                append(dir, name, info.stx_ino, folder, folder ? 0 : info.stx_blocks * 512, info.stx_atime.tv_sec,
                       info.stx_mtime.tv_sec, info.stx_nlink, S_ISREG(info.stx_mode));
                return;
            }
        }
#endif
        struct stat st;
        if (fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) < 0) {
            ++progress.skipped;
            return;
        }
        if (uint64_t(st.st_dev) != device) return;
        bool folder = S_ISDIR(st.st_mode);
        append(dir, name, st.st_ino, folder, folder ? 0 : uint64_t(st.st_blocks) * 512, st.st_atime, st.st_mtime,
               st.st_nlink, S_ISREG(st.st_mode));
    }

#ifdef __APPLE__
    // Darwin packs fields on four-byte boundaries, even for 64-bit values.
    template <class T> static T take(const char *&field) {
        T value;
        std::memcpy(&value, field, sizeof value);
        field += sizeof value;
        return value;
    }
    bool bulk(int fd, Directory &dir) {
        struct attrlist attrs{};
        attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
        attrs.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID |
                           ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME | ATTR_CMN_FILEID;
        attrs.dirattr = ATTR_DIR_MOUNTSTATUS;
        attrs.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE;
        alignas(8) char buf[64 * 1024];
        bool started = false;
        while (!stopped()) {
            int count = getattrlistbulk(fd, &attrs, buf, sizeof buf, 0);
            if (count < 0) {
                if (errno == EINTR) continue;
                if (started) {
                    if (!dir.parent) rootError = std::strerror(errno);
                    dir.unread = true;
                    ++progress.skipped;
                }
                return started;
            }
            if (!count) break;
            started = true;
            const char *record = buf;
            for (int i = 0; i < count; ++i) {
                const char *p = record;
                record += take<uint32_t>(p);
                auto a = take<attribute_set_t>(p);
                if ((a.commonattr & ATTR_CMN_ERROR) && take<uint32_t>(p)) {
                    ++progress.skipped;
                    continue;
                }
                if (!(a.commonattr & ATTR_CMN_NAME)) {
                    ++progress.skipped;
                    continue;
                }
                const char *base = p;
                const char *name = base + take<attrreference_t>(p).attr_dataoffset;
                constexpr auto required =
                    ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME | ATTR_CMN_FILEID;
                if ((a.commonattr & required) != required) {
                    statEntry(fd, dir, name);
                    continue;
                }
                auto dev = take<dev_t>(p);
                auto type = take<fsobj_type_t>(p);
                auto modified = take<timespec>(p);
                auto access = take<timespec>(p);
                auto inode = take<uint64_t>(p);
                if (uint64_t(dev) != device) continue;
                if ((a.dirattr & ATTR_DIR_MOUNTSTATUS) && (take<uint32_t>(p) & DIR_MNTSTATUS_MNTPOINT)) continue;
                const bool folder = type == VDIR;
                if (!folder && (a.fileattr & attrs.fileattr) != attrs.fileattr) {
                    statEntry(fd, dir, name);
                    continue;
                }
                auto links = (a.fileattr & ATTR_FILE_LINKCOUNT) ? take<uint32_t>(p) : 1;
                auto size = (a.fileattr & ATTR_FILE_ALLOCSIZE) ? take<off_t>(p) : 0;
                append(dir, name, inode, folder, size, access.tv_sec, modified.tv_sec, links, type == VREG);
            }
        }
        return true;
    }
#endif
    void read(Job &job) {
        auto &dir = *job.dir;
        dir.cleanup = dir.parent ? classify(job.path, dir.parent->cleanup) : rootGroup(job.path);
        int fd = open(job.path.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
        DirectoryHandle handle{fd};
        auto failed = [&](int err) {
            ++progress.skipped;
            dir.unread = true;
            if (!dir.parent) rootError = std::strerror(err);
        };
        if (fd < 0) {
            failed(errno);
            return;
        }
        struct stat st;
        if (fstat(fd, &st) < 0 || uint64_t(st.st_dev) != device || st.st_ino != dir.inode) {
            failed(ESTALE);
            return;
        }
        journal.observe(job.path);
#ifdef __APPLE__
        if (bulk(fd, dir)) return;
#endif
        DIR *stream = handle.stream = fdopendir(fd);
        if (!stream) {
            failed(errno);
            return;
        }
        while (!stopped()) {
            errno = 0;
            auto *ent = readdir(stream);
            if (!ent) {
                if (errno) failed(errno);
                break;
            }
            const char *n = ent->d_name;
            if (n[0] == '.' && (n[1] == 0 || (n[1] == '.' && n[2] == 0))) continue;
            statEntry(fd, dir, n);
        }
    }
    void publish(std::vector<Job> &children, bool finished, Directory *linked = nullptr) {
        bool wake;
        {
            std::lock_guard lock(mutex);
            if (linked) linkedDirs.push_back(linked);
            if (finished) --outstanding;
            outstanding += children.size();
            wake = !outstanding || !children.empty() || stopped();
            for (auto &child : children) queue.push_back(std::move(child));
        }
        if (wake) ready.notify_all();
        children.clear();
    }
    void run() {
        std::vector<Job> children;
        for (;;) {
            Job job;
            {
                std::unique_lock lock(mutex);
                ready.wait(lock, [&] { return !queue.empty() || !outstanding || stopped(); });
                if (!outstanding || stopped()) {
                    ready.notify_all();
                    return;
                }
                job = std::move(queue.back());
                queue.pop_back();
            }
            read(job);
            if (stopped()) {
                std::lock_guard lock(mutex);
                ready.notify_all();
                return;
            }
            auto &dir = *job.dir;
            if (dir.items.capacity() > dir.items.size() * 5 / 4) dir.items.shrink_to_fit();
            if (dir.names.capacity() > dir.names.size() * 5 / 4) dir.names.shrink_to_fit();
            progress.entries.fetch_add(dir.items.size() % 4096, std::memory_order_relaxed);
            if (!job.path.empty() && job.path.back() != '/') job.path += '/';
            for (auto &e : dir.items) {
                if (stopped()) break;
                if (!e.folder) continue;
                auto *ancestor = &dir;
                while (ancestor && ancestor->inode != e.inode) ancestor = ancestor->parent;
                if (!ancestor) children.push_back({e.folder.get(), job.path + dir.name(e)});
                if (children.size() == 128) publish(children, false);
            }
            publish(children, true, dir.hasLinks ? &dir : nullptr);
        }
    }
    void work() noexcept {
        try {
            run();
        } catch (...) {
            std::lock_guard lock(mutex);
            if (!failure) failure = std::current_exception();
            failed = true;
            ready.notify_all();
        }
    }
};

void summarize(Directory &dir) {
    dir.newest = dir.lastModified = 0;
    dir.bytes = 0;
    dir.descendants = dir.items.size();
    dir.hasLinks = false;
    for (auto &e : dir.items) {
        dir.hasLinks |= containsLinks(e);
        if (e.folder) {
            dir.descendants += e.folder->descendants;
            e.bytes = e.folder->bytes;
            e.accessed = e.folder->newest;
            e.modified = e.folder->lastModified;
        }
        dir.newest = std::max(dir.newest, e.accessed);
        dir.lastModified = std::max(dir.lastModified, e.modified);
    }
    auto order = [&](const Entry &a, const Entry &b) {
        return a.bytes != b.bytes ? a.bytes > b.bytes : std::strcmp(dir.name(a), dir.name(b)) < 0;
    };
    if (!std::is_sorted(dir.items.begin(), dir.items.end(), order))
        std::sort(dir.items.begin(), dir.items.end(), order);
    uint8_t band = 0;
    for (auto &e : dir.items) {
        e.end = (dir.bytes += e.bytes);
        if (e.folder) e.folder->band = band++;
    }
}
void finish(Directory &dir, Progress &p) {
    if (p.cancel) return;
    for (auto &e : dir.items) {
        if (e.folder) finish(*e.folder, p);
        if (p.cancel) return;
    }
    summarize(dir);
}
void deduplicate(Scan &s, const std::vector<Directory *> &dirs, Progress &progress) {
    struct Links {
        Directory *parent;
        Entry *keeper;
        size_t count;
    };
    std::unordered_map<uint64_t, Links> links;
    for (auto *dir : dirs) {
        for (auto &e : dir->items) {
            if (progress.cancel) return;
            if (!e.linked) continue;
            auto [it, first] = links.try_emplace(e.inode, Links{dir, &e, 1});
            if (first) continue;
            auto &group = it->second;
            ++group.count;
            if (pathOf(s, *dir, &e) < pathOf(s, *group.parent, group.keeper)) {
                group.keeper->bytes = 0;
                group.keeper = &e;
                group.parent = dir;
            } else
                e.bytes = 0;
        }
    }
    for (const auto &pair : links) {
        const auto &group = pair.second;
        if (group.count != group.keeper->linkCount) {
            s.needsFullScan = true;
            break;
        }
    }
}
void runPool(Workers &w, unsigned count) {
    if (w.queue.empty()) return;
    w.outstanding = w.queue.size();
    count = count ? std::clamp(count, 1u, 32u) : std::clamp(std::thread::hardware_concurrency(), 2u, 8u);
    std::vector<std::thread> threads;
    threads.reserve(count - 1);
    for (unsigned i = 1; i < count; ++i) {
        try {
            threads.emplace_back([&] { w.work(); });
        } catch (const std::exception &) {
            break;
        }
    }
    w.work();
    for (auto &t : threads) t.join();
    if (w.failure) std::rethrow_exception(w.failure);
}
}

std::unique_ptr<Scan> scan(const std::string &path, Progress &progress, unsigned count) {
    auto result = std::make_unique<Scan>();
    result->path = path;
    struct stat st;
    if (lstat(path.c_str(), &st) < 0) {
        result->error = std::strerror(errno);
        return result;
    }
    if (!S_ISDIR(st.st_mode)) {
        result->error = std::strerror(ENOTDIR);
        return result;
    }
    result->root.inode = st.st_ino;
    result->device = uint64_t(st.st_dev);
    result->strategy = "full";
    result->journal = std::make_shared<Journal>(path);
    Workers workers(progress, *result);
    workers.queue.push_back({&result->root, path});
    runPool(workers, count);
    if (!workers.linkedDirs.empty()) deduplicate(*result, workers.linkedDirs, progress);
    result->skipped = progress.skipped;
    result->error = workers.rootError;
    if (!progress.cancel) {
        finish(result->root, progress);
        measureVolume(*result);
    }
    if (progress.cancel) result->needsFullScan = true;
    return result;
}

std::unique_ptr<Directory> removeEntry(Directory &dir, const Entry *item) {
    auto it = dir.items.begin() + (item - dir.items.data());
    auto removed = std::move(it->folder);
    dir.items.erase(it);
    for (auto *d = &dir; d; d = d->parent) summarize(*d);
    return removed;
}

std::shared_ptr<Scan> reindex(std::shared_ptr<Scan> old, Progress &p, unsigned count) {
    auto full = [&]() -> std::shared_ptr<Scan> {
        p.entries = 0;
        p.skipped = 0;
        const auto path = old->path;
        old.reset();
        return scan(path, p, count);
    };
    std::vector<std::string> changes;
    struct stat st;
    if (old->needsFullScan || old->skipped || lstat(old->path.c_str(), &st) ||
        uint64_t(st.st_dev) != old->device || st.st_ino != old->root.inode || !old->journal->drain(changes))
        return full();
    measureVolume(*old);
    if (changes.empty()) {
        old->strategy = "unchanged";
        return old;
    }
    // A parent may invalidate the child paths later in this batch.
    std::sort(changes.begin(), changes.end());
    Workers w(p, *old);
    const std::string prefix = old->path.back() == '/' ? old->path : old->path + '/';
    std::unordered_set<Directory *> dirty;
    std::unordered_set<const Directory *> freshRoots;
    for (const auto &path : changes) {
        if (p.cancel) break;
        Directory *d = &old->root;
        if (path != old->path) {
            if (path.compare(0, prefix.size(), prefix) != 0) return full();
            size_t i = prefix.size();
            while (d && i < path.size()) {
                auto end = path.find('/', i);
                std::string_view name(path.data() + i, (end == path.npos ? path.size() : end) - i);
                auto it = std::find_if(d->items.begin(), d->items.end(),
                                       [&](auto &e) { return e.folder && name == d->name(e); });
                d = it == d->items.end() ? nullptr : it->folder.get();
                if (freshRoots.count(d)) {
                    d = nullptr;
                    break;
                }
                if (end == path.npos) break;
                i = end + 1;
            }
            if (!d) continue;
        }
        Directory next;
        next.inode = d->inode;
        next.parent = d->parent;
        Job job{&next, path};
        w.read(job);
        if (p.cancel) break;
        if (p.skipped || next.hasLinks) return full();
        p.entries += next.items.size() % 4096;
        std::unordered_map<std::string_view, Entry *> folders;
        for (auto &e : d->items) {
            if (e.linked) return full();
            if (e.folder) folders.emplace(d->name(e), &e);
        }
        std::vector<Directory *> fresh;
        for (auto &e : next.items) {
            if (!e.folder) continue;
            auto found = folders.find(next.name(e));
            if (found != folders.end() && found->second->inode == e.inode)
                e.folder = std::move(found->second->folder);
            else {
                auto *a = d;
                while (a && a->inode != e.inode) a = a->parent;
                if (!a) {
                    fresh.push_back(e.folder.get());
                    w.queue.push_back({e.folder.get(), path + (path.back() == '/' ? "" : "/") + next.name(e)});
                }
            }
            e.folder->parent = d;
            e.folder->nameOffset = e.nameOffset;
        }
        for (const auto &e : d->items)
            if (e.folder && e.folder->hasLinks) return full();
        d->names.swap(next.names);
        d->items.swap(next.items);
        runPool(w, count);
        if (p.cancel) break;
        if (p.skipped || !w.linkedDirs.empty()) return full();
        for (auto *child : fresh) {
            freshRoots.insert(child);
            finish(*child, p);
        }
        for (auto *a = d; a; a = a->parent)
            if (!dirty.insert(a).second) break;
    }
    std::vector<std::pair<size_t, Directory *>> ordered;
    for (auto *d : dirty) {
        size_t depth = 0;
        for (auto *a = d->parent; a; a = a->parent) ++depth;
        ordered.emplace_back(depth, d);
    }
    std::sort(ordered.begin(), ordered.end(), [](auto a, auto b) { return a.first > b.first; });
    for (auto &item : ordered) {
        if (p.cancel) break;
        summarize(*item.second);
    }
    old->strategy = "incremental";
    old->needsFullScan = p.cancel;
    return old;
}

}
