#include "spiral.hpp"
#include "journal.hpp"
#include "local_io.hpp"
#include <algorithm>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <mutex>
#include <limits>
#include <limits.h>
#include <stdexcept>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <string_view>
#include <unistd.h>
#include <sys/attr.h>
#include <sys/vnode.h>

namespace spiral {
int openScanDirectory(const std::string &path) {
    constexpr int readable = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW;
    int fd = open(path.c_str(), readable);
    if (fd >= 0 || errno != ENAMETOOLONG || path.empty() || path.front() != '/') return fd;
    // Split a long path into components while keeping only one parent open.
    constexpr int searchable = O_SEARCH | O_CLOEXEC | O_NOFOLLOW;
    fd = open("/", searchable);
    size_t offset = 1;
    while (fd >= 0 && offset < path.size()) {
        auto end = path.find('/', offset);
        if (end == offset) {
            ++offset;
            continue;
        }
        auto length = (end == path.npos ? path.size() : end) - offset;
        if (length > NAME_MAX) {
            close(fd);
            errno = ENAMETOOLONG;
            return -1;
        }
        char component[NAME_MAX + 1];
        std::memcpy(component, path.data() + offset, length);
        component[length] = '\0';
        const bool last = end == path.npos || end == path.size() - 1;
        int next = openat(fd, component, last ? readable : searchable);
        int error = errno;
        close(fd);
        fd = next;
        if (fd < 0) errno = error;
        if (last) return fd;
        offset = end + 1;
    }
    return fd;
}

namespace {
struct DirectoryHandle {
    int fd;
    DIR *stream = nullptr;
    ~DirectoryHandle() {
        int error = errno;
        if (stream)
            closedir(stream);
        else if (fd >= 0)
            close(fd);
        errno = error;
    }
};
struct Job {
    Directory *dir;
    std::string path;
};

int statRoot(const std::string &path, struct stat *st) {
    int rc = lstat(path.c_str(), st);
    if (!rc || errno != ENAMETOOLONG) return rc;
    DirectoryHandle dir{openScanDirectory(path)};
    return dir.fd < 0 ? -1 : fstat(dir.fd, st);
}

bool volumeStats(const std::string &path, struct statfs &volume) {
    if (!statfs(path.c_str(), &volume)) return true;
    if (errno != ENAMETOOLONG) return false;
    DirectoryHandle dir{openScanDirectory(path)};
    return dir.fd >= 0 && !fstatfs(dir.fd, &volume);
}

uint32_t timestamp(int64_t seconds) {
    return seconds > 0 && seconds <= UINT32_MAX ? uint32_t(seconds) : 0;
}

struct Workers {
    Progress &progress;
    uint64_t device;
    Measure measure;
    std::mutex mutex;
    std::atomic<bool> failed{false};
    bool stopped() const { return failed || progress.cancel; }
    std::condition_variable ready;
    std::vector<Job> queue;
    size_t outstanding = 1;
    size_t visited = 0;
    std::vector<Directory *> linkedDirs;
    std::string rootError;
    std::exception_ptr failure;
    Workers(Progress &p, const Scan &s) : progress(p), device(s.device), measure(s.measure) {}

    void append(Directory &dir, const char *name, size_t length, uint64_t inode, bool folder, uint64_t allocated,
                uint64_t logical, int64_t accessed, timespec modified, uint32_t links, bool regular,
                bool offline) {
        if (dir.names.size() > std::numeric_limits<uint32_t>::max() - length)
            throw std::length_error("More than 4 GiB of filenames in one directory.");
        auto &e = dir.items.emplace_back();
        e.bytes = measure == Measure::Allocated ? allocated : logical;
        e.otherBytes = measure == Measure::Allocated ? logical : allocated;
        e.inode = inode;
        e.linked = !folder && links > 1;
        if (e.linked || (!folder && offline)) {
            if (!dir.extras) dir.extras = std::make_unique<Directory::Extras>();
            dir.extras->emplace(inode, Directory::Metadata{links, offline});
            dir.hasLinks |= e.linked;
        }
        e.regular = regular;
        e.accessed = timestamp(accessed);
        e.modified = timestamp(modified.tv_sec);
        e.modifiedNanos = modified.tv_nsec;
        e.nameOffset = dir.names.size();
        dir.names.insert(dir.names.end(), name, name + length);
        if (folder) {
            e.folder = std::make_unique<Directory>();
            e.folder->parent = &dir;
            e.folder->nameOffset = e.nameOffset;
            e.folder->inode = inode;
            e.folder->offline = offline;
        }
    }
    void missedEntry(Directory &dir) {
        ++dir.missed;
        ++progress.skipped;
    }
    void unreadDirectory(Directory &dir, int error) {
        ++progress.skipped;
        dir.unread = true;
        if (!dir.parent) rootError = std::strerror(error);
    }
    void statEntry(int fd, Directory &dir, const char *name) {
        struct stat st;
        if (fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) < 0) {
            missedEntry(dir);
            return;
        }
        if (uint64_t(st.st_dev) != device) return;
        bool folder = S_ISDIR(st.st_mode);
        append(dir, name, std::strlen(name) + 1, st.st_ino, folder, folder ? 0 : uint64_t(st.st_blocks) * 512,
               folder ? 0 : st.st_size, st.st_atime, st.st_mtimespec, st.st_nlink, S_ISREG(st.st_mode),
               st.st_flags & SF_DATALESS);
    }

    struct Record {
        const char *field, *end;
        // Darwin packs fields on four-byte boundaries, even for 64-bit values.
        template <class T> bool read(T &value) {
            if (size_t(end - field) < sizeof value) return false;
            std::memcpy(&value, field, sizeof value);
            field += sizeof value;
            return true;
        }
    };
    bool readRecord(int fd, Directory &dir, Record fields, const attrlist &attrs) {
        attribute_set_t a;
        if (!fields.read(a)) return false;
        int error;
        if ((a.commonattr & ATTR_CMN_ERROR) && (!fields.read(error) || error)) return false;
        if (!(a.commonattr & ATTR_CMN_NAME)) return false;
        const char *base = fields.field;
        attrreference_t nameRef;
        if (!fields.read(nameRef) || nameRef.attr_dataoffset < int(sizeof nameRef) ||
            nameRef.attr_dataoffset > fields.end - base || !nameRef.attr_length)
            return false;
        const char *name = base + nameRef.attr_dataoffset;
        if (nameRef.attr_length > size_t(fields.end - name)) return false;
        auto *terminator = static_cast<const char *>(std::memchr(name, 0, nameRef.attr_length));
        if (!terminator || terminator == name) return false;
        std::string_view filename(name, terminator - name);
        if (filename == "." || filename == ".." || filename.find('/') != filename.npos) return false;
        // Attribute data must end before the variable-length filename.
        fields.end = name;
        constexpr auto required = ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME |
                                  ATTR_CMN_FLAGS | ATTR_CMN_FILEID;
        if ((a.commonattr & required) != required) {
            statEntry(fd, dir, name);
            return true;
        }
        dev_t dev;
        fsobj_type_t type;
        timespec modified, access;
        uint32_t flags;
        uint64_t inode;
        if (!fields.read(dev) || !fields.read(type) || !fields.read(modified) || !fields.read(access) ||
            !fields.read(flags) || !fields.read(inode))
            return false;
        if (uint64_t(dev) != device) return true;
        if (a.dirattr & ATTR_DIR_MOUNTSTATUS) {
            uint32_t mount;
            if (!fields.read(mount)) return false;
            if (mount & DIR_MNTSTATUS_MNTPOINT) return true;
        }
        const bool folder = type == VDIR;
        if (!folder && (a.fileattr & attrs.fileattr) != attrs.fileattr) {
            statEntry(fd, dir, name);
            return true;
        }
        uint32_t links = 1;
        off_t size = 0, length = 0;
        if (((a.fileattr & ATTR_FILE_LINKCOUNT) && !fields.read(links)) ||
            ((a.fileattr & ATTR_FILE_ALLOCSIZE) && !fields.read(size)) ||
            ((a.fileattr & ATTR_FILE_DATALENGTH) && !fields.read(length)))
            return false;
        append(dir, name, filename.size() + 1, inode, folder, size, length, access.tv_sec, modified, links,
               type == VREG, flags & SF_DATALESS);
        return true;
    }
    bool bulk(int fd, Directory &dir) {
        struct attrlist attrs{};
        attrs.bitmapcount = ATTR_BIT_MAP_COUNT;
        attrs.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID |
                           ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME | ATTR_CMN_FLAGS |
                           ATTR_CMN_FILEID;
        attrs.dirattr = ATTR_DIR_MOUNTSTATUS;
        attrs.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE | ATTR_FILE_DATALENGTH;
        alignas(8) char buf[64 * 1024];
        bool started = false;
        while (!stopped()) {
            int count = getattrlistbulk(fd, &attrs, buf, sizeof buf, 0);
            if (count < 0) {
                if (errno == EINTR) continue;
                if (started) unreadDirectory(dir, errno);
                return started;
            }
            if (!count) break;
            started = true;
            Record records{buf, buf + sizeof buf};
            size_t before = dir.items.size();
            for (int i = 0; i < count; ++i) {
                uint32_t length;
                if (!records.read(length) || length < sizeof length ||
                    length - sizeof length > size_t(records.end - records.field)) {
                    unreadDirectory(dir, EIO);
                    break;
                }
                const char *end = records.field + (length - sizeof length);
                if (!readRecord(fd, dir, {records.field, end}, attrs)) missedEntry(dir);
                records.field = end;
            }
            progress.entries.fetch_add(dir.items.size() - before, std::memory_order_relaxed);
            if (dir.unread) return true;
        }
        return true;
    }
    void read(Job &job) {
        auto &dir = *job.dir;
        dir.cleanup = dir.parent ? classify(job.path, dir.parent->cleanup) : rootGroup(job.path);
        if (dir.offline) {
            dir.unread = true;
            ++progress.skipped;
            return;
        }
        int fd = openScanDirectory(job.path);
        DirectoryHandle handle{fd};
        if (fd < 0) {
            unreadDirectory(dir, errno);
            return;
        }
        struct stat st;
        if (fstat(fd, &st) < 0 || uint64_t(st.st_dev) != device || st.st_ino != dir.inode) {
            unreadDirectory(dir, ESTALE);
            return;
        }
        if (st.st_flags & SF_DATALESS) {
            dir.offline = dir.unread = true;
            ++progress.skipped;
            if (!dir.parent) rootError = "This folder is only available in the cloud.";
            return;
        }
        if (bulk(fd, dir)) return;
        DIR *stream = handle.stream = fdopendir(fd);
        if (!stream) {
            unreadDirectory(dir, errno);
            return;
        }
        size_t reported = 0;
        while (!stopped()) {
            errno = 0;
            auto *ent = readdir(stream);
            if (!ent) {
                if (errno) unreadDirectory(dir, errno);
                break;
            }
            const char *n = ent->d_name;
            if (n[0] == '.' && (n[1] == 0 || (n[1] == '.' && n[2] == 0))) continue;
            statEntry(fd, dir, n);
            if (dir.items.size() - reported >= 128) {
                progress.entries.fetch_add(dir.items.size() - reported, std::memory_order_relaxed);
                reported = dir.items.size();
            }
        }
        if (dir.items.size() != reported)
            progress.entries.fetch_add(dir.items.size() - reported, std::memory_order_relaxed);
    }
    void publish(std::vector<Job> &children, bool finished, Directory *linked = nullptr) {
        bool wake;
        {
            std::lock_guard lock(mutex);
            if (linked) linkedDirs.push_back(linked);
            if (finished) --outstanding;
            outstanding += children.size();
            if (progress.stage.load(std::memory_order_relaxed) == Progress::Stage::Folders) {
                if (finished) ++visited;
                progress.total.store(visited + outstanding, std::memory_order_relaxed);
                progress.completed.store(visited, std::memory_order_relaxed);
            }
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
    dir.bytes = dir.otherBytes = 0;
    dir.descendants = dir.items.size();
    dir.skipped = uint64_t(dir.missed) + dir.unread;
    dir.cloudOnly = dir.offline;
    dir.hasLinks = false;
    for (auto &e : dir.items) {
        dir.hasLinks |= containsLinks(e);
        if (e.folder) {
            dir.descendants += e.folder->descendants;
            dir.skipped += e.folder->skipped;
            dir.cloudOnly += e.folder->cloudOnly;
            e.bytes = e.folder->bytes;
            e.otherBytes = e.folder->otherBytes;
            e.accessed = e.folder->newest;
            e.modified = e.folder->lastModified;
        } else if (dir.isOffline(e))
            ++dir.cloudOnly;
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
        dir.otherBytes += e.otherBytes;
        if (e.folder) e.folder->band = band++;
    }
}
void swapSizes(Directory &dir) {
    for (auto &entry : dir.items) {
        if (entry.folder)
            swapSizes(*entry.folder);
        else
            std::swap(entry.bytes, entry.otherBytes);
    }
    summarize(dir);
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
                group.keeper->bytes = group.keeper->otherBytes = 0;
                group.keeper = &e;
                group.parent = dir;
            } else
                e.bytes = e.otherBytes = 0;
        }
    }
    for (const auto &pair : links) {
        const auto &group = pair.second;
        if (group.count != group.parent->linkCount(*group.keeper)) {
            s.needsFullScan = true;
            break;
        }
    }
}
void retrySkipped(const Scan &scan, const Directory &dir, std::vector<std::string> &changes) {
    if (!dir.skipped) return;
    if (dir.unread || dir.missed) changes.push_back(pathOf(scan, dir));
    for (auto &entry : dir.items)
        if (entry.folder && entry.folder->skipped) retrySkipped(scan, *entry.folder, changes);
}
void runPool(Workers &w, unsigned count) {
    if (w.queue.empty()) return;
    w.outstanding = w.queue.size();
    count = count ? std::clamp(count, 1u, 32u) : std::clamp(std::thread::hardware_concurrency(), 2u, 8u);
    std::vector<std::thread> threads;
    threads.reserve(count - 1);
    for (unsigned i = 1; i < count; ++i) {
        try {
            threads.emplace_back([&] {
                LocalIO local;
                w.work();
            });
        } catch (const std::exception &) {
            break;
        }
    }
    w.work();
    for (auto &t : threads) t.join();
    if (w.failure) std::rethrow_exception(w.failure);
}
}

VolumeSpace volumeSpace(const char *path) {
    struct statvfs volume{};
    if (statvfs(path, &volume)) {
        if (errno != ENAMETOOLONG) return {};
        DirectoryHandle dir{openScanDirectory(path)};
        if (dir.fd < 0 || fstatvfs(dir.fd, &volume)) return {};
    }
    return {uint64_t(volume.f_blocks) * volume.f_frsize, uint64_t(volume.f_bavail) * volume.f_frsize};
}

void changeMeasure(Scan &scan, Measure measure) {
    if (measure == scan.measure) return;
    swapSizes(scan.root);
    scan.measure = measure;
}

std::unique_ptr<Scan> scan(const std::string &path, Progress &progress, unsigned count, Measure measure) {
    LocalIO local;
    auto result = std::make_unique<Scan>();
    result->measure = measure;
    result->path = path;
    struct stat st;
    if (statRoot(path, &st) < 0) {
        result->error = std::strerror(errno);
        return result;
    }
    if (!S_ISDIR(st.st_mode)) {
        result->error = std::strerror(ENOTDIR);
        return result;
    }
    if (st.st_flags & SF_DATALESS) {
        result->error = "This folder is only available in the cloud.";
        return result;
    }
    result->root.inode = st.st_ino;
    result->device = uint64_t(st.st_dev);
    result->strategy = "full";
    result->journal = std::make_shared<Journal>(path);
    // Only a mount root has a filesystem-wide item count. A folder scan
    // discovers more work as it goes, so report its known directories.
    struct statfs volume{};
    if (volumeStats(path, volume) && path == volume.f_mntonname && volume.f_files != UINT64_MAX &&
        volume.f_files > volume.f_ffree) {
        progress.total = volume.f_files - volume.f_ffree;
        progress.stage = Progress::Stage::Volume;
    } else {
        progress.total = 1;
        progress.stage = Progress::Stage::Folders;
    }
    Workers workers(progress, *result);
    workers.queue.push_back({&result->root, path});
    runPool(workers, count);
    if (!progress.cancel) progress.stage = Progress::Stage::Mapping;
    if (!workers.linkedDirs.empty()) deduplicate(*result, workers.linkedDirs, progress);
    result->skipped = progress.skipped;
    result->error = workers.rootError;
    if (!progress.cancel) {
        finish(result->root, progress);
        result->volume = volumeSpace(path.c_str());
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

std::shared_ptr<Scan> reindex(std::shared_ptr<Scan> old, Progress &p, unsigned count,
                              const std::vector<std::string> &changedFolders) {
    if (p.cancel) return old;
    LocalIO local;
    auto full = [&]() -> std::shared_ptr<Scan> {
        p.stage = Progress::Stage::Preparing;
        p.completed = 0;
        p.total = 0;
        p.entries = 0;
        p.skipped = 0;
        const auto path = old->path;
        const auto measure = old->measure;
        old.reset();
        return scan(path, p, count, measure);
    };
    // FlushSync drains the daemon but a just-finished write can still be in
    // a kernel batch. Give recent external writes a brief delivery window.
    auto drainAfter = std::chrono::steady_clock::now() + std::chrono::milliseconds(35);
    std::vector<std::string> changes;
    struct stat st;
    if (old->needsFullScan || !old->journal || statRoot(old->path, &st) || (st.st_flags & SF_DATALESS) ||
        uint64_t(st.st_dev) != old->device || st.st_ino != old->root.inode)
        return full();
    old->volume = volumeSpace(old->path.c_str());
    if (changedFolders.empty()) std::this_thread::sleep_until(drainAfter);
    if (p.cancel) return old;
    if (!old->journal->drain(changes)) return full();
    // A canceled refresh must account for events already drained.
    old->needsFullScan = true;
    // Permissions and cloud availability can change without a journal event.
    // Retry just the incomplete listings, along with edits from recent cleanup.
    retrySkipped(*old, old->root, changes);
    changes.insert(changes.end(), changedFolders.begin(), changedFolders.end());
    if (changes.empty()) {
        old->strategy = "unchanged";
        old->needsFullScan = false;
        return old;
    }

    struct Update {
        Directory next;
        std::unordered_map<std::string_view, Entry *> retained;
        std::vector<std::pair<Entry *, Entry *>> reuse;
    };
    std::unordered_map<Directory *, Update> updates;
    std::unordered_set<Directory *> dirty;
    // FSEvents reports firmlinked paths such as /Users and /Library without
    // the Data mount prefix even when we watched the writable startup volume.
    constexpr std::string_view data = "/System/Volumes/Data";
    if (old->path == data || old->path.compare(0, data.size() + 1, "/System/Volumes/Data/") == 0) {
        for (auto &path : changes) {
            if (path.empty() || path.front() != '/') return full();
            if (path == "/")
                path = data;
            else if (path != data && path.compare(0, data.size() + 1, "/System/Volumes/Data/"))
                path.insert(0, data);
        }
    }
    std::sort(changes.begin(), changes.end());
    changes.erase(std::unique(changes.begin(), changes.end()), changes.end());
    p.total = changes.size();
    p.stage = Progress::Stage::Changes;
    Workers w(p, *old);
    const std::string prefix = old->path.back() == '/' ? old->path : old->path + '/';
    for (size_t index = 0; index < changes.size(); ++index) {
        if (p.cancel) return old;
        p.completed = index;
        const auto &path = changes[index];
        Directory *d = &old->root;
        if (path != old->path) {
            if (path.compare(0, prefix.size(), prefix) != 0) return full();
            size_t i = prefix.size();
            while (d && i < path.size()) {
                auto end = path.find('/', i);
                std::string_view name(path.data() + i, (end == path.npos ? path.size() : end) - i);
                auto staged = updates.find(d);
                if (staged != updates.end()) {
                    // Newly discovered subtrees are already scanned in full.
                    auto &retained = staged->second.retained;
                    auto found = retained.find(name);
                    d = found == retained.end() ? nullptr : found->second->folder.get();
                } else {
                    auto it = std::find_if(d->items.begin(), d->items.end(),
                                           [&](auto &e) { return e.folder && name == d->name(e); });
                    // A child event can arrive without the new parent's create
                    // event. Without a fresh listing, absence is uncertain.
                    if (it == d->items.end()) return full();
                    d = it->folder.get();
                }
                if (end == path.npos) break;
                i = end + 1;
            }
            if (!d) continue;
        }
        auto [staged, firstVisit] = updates.try_emplace(d);
        if (!firstVisit) continue;
        auto &update = staged->second;
        auto &next = update.next;
        next.inode = d->inode;
        next.parent = d->parent;
        Job job{&next, path};
        w.read(job);
        if (p.cancel) return old;
        if (!w.rootError.empty() || next.hasLinks || (next.unread && !d->unread)) return full();
        std::unordered_map<std::string_view, Entry *> folders;
        for (auto &e : d->items) {
            if (e.linked) return full();
            if (e.folder) folders.emplace(d->name(e), &e);
        }
        std::vector<Directory *> fresh;
        for (auto &e : next.items) {
            if (!e.folder) continue;
            auto found = folders.find(next.name(e));
            if (found != folders.end() && found->second->inode == e.inode &&
                found->second->folder->offline == e.folder->offline) {
                update.retained.emplace(*found);
                update.reuse.emplace_back(found->second, &e);
                folders.erase(found);
            } else {
                auto *a = d;
                while (a && a->inode != e.inode) a = a->parent;
                if (!a) {
                    fresh.push_back(e.folder.get());
                    w.queue.push_back({e.folder.get(), path + (path.back() == '/' ? "" : "/") + next.name(e)});
                }
            }
        }
        for (const auto &removed : folders)
            if (removed.second->folder->hasLinks) return full();
        runPool(w, count);
        if (p.cancel) return old;
        if (!w.linkedDirs.empty()) return full();
        for (auto *child : fresh) finish(*child, p);
        for (auto *a = d; a; a = a->parent)
            if (!dirty.insert(a).second) break;
    }
    p.completed = changes.size();
    p.stage = Progress::Stage::Mapping;
    std::vector<std::pair<size_t, Directory *>> ordered;
    for (auto *d : dirty) {
        size_t depth = 0;
        for (auto *a = d->parent; a; a = a->parent) ++depth;
        ordered.emplace_back(depth, d);
    }
    std::sort(ordered.begin(), ordered.end(), [](auto a, auto b) { return a.first > b.first; });
    if (!p.beginCommit()) return old;

    // All I/O and allocations have finished. Commit without cancellation
    // points so every parent is consistent with its children.
    for (auto &[d, update] : updates) {
        for (auto [before, after] : update.reuse) after->folder = std::move(before->folder);
        d->names.swap(update.next.names);
        d->items.swap(update.next.items);
        d->extras.swap(update.next.extras);
        d->unread = update.next.unread;
        d->offline = update.next.offline;
        d->missed = update.next.missed;
        for (auto &entry : d->items) {
            if (!entry.folder) continue;
            entry.folder->parent = d;
            entry.folder->nameOffset = entry.nameOffset;
        }
    }
    for (auto &item : ordered) summarize(*item.second);
    old->skipped = old->root.skipped;
    old->strategy = "incremental";
    old->needsFullScan = false;
    return old;
}

}
