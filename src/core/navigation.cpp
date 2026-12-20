#include "listing.hpp"
#include "local_io.hpp"
#include <algorithm>
#include <cerrno>
#include <dirent.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace spiral {
namespace {
using FolderPath = std::vector<ViewState::Part>;
FolderPath folderPath(const Directory *dir) {
    FolderPath ancestors;
    for (; dir && dir->parent; dir = dir->parent) {
        ancestors.push_back({dir->parent->names.data() + dir->nameOffset, dir->inode});
    }
    std::reverse(ancestors.begin(), ancestors.end());
    return ancestors;
}

const Entry *findEntry(const Directory &dir, std::string_view name) {
    const auto found = std::find_if(dir.items.begin(), dir.items.end(),
                                    [&](const Entry &entry) { return name == dir.name(entry); });
    return found == dir.items.end() ? nullptr : &*found;
}

const Directory *findFolder(const Directory &root, const FolderPath &path, bool exact = false) {
    const Directory *dir = &root;
    for (const auto &[name, inode] : path) {
        const auto *entry = findEntry(*dir, name);
        if (!entry || !entry->folder || entry->inode != inode) return exact ? nullptr : dir;
        dir = entry->folder.get();
    }
    return dir;
}

}

Item locate(const Scan &scan, std::string_view path, uint64_t inode) {
    if (!inode || path.size() <= scan.path.size() || path.substr(0, scan.path.size()) != scan.path) return {};
    if (scan.path != "/" && path[scan.path.size()] != '/') return {};
    path.remove_prefix(scan.path.size() + (scan.path == "/" ? 0 : 1));
    const Directory *dir = &scan.root;
    for (;;) {
        auto slash = path.find('/');
        const Entry *item = findEntry(*dir, path.substr(0, slash));
        if (!item) return {};
        if (slash == path.npos) return item->inode == inode ? Item{dir, item} : Item{};
        if (!item->folder) return {};
        dir = item->folder.get();
        path.remove_prefix(slash + 1);
    }
}

ViewState::ViewState(const Scan &s, const Directory &dir, Item selected)
    : location(folderPath(&dir)), rootPath(s.path), device(s.device), inode(s.root.inode) {
    if (selected.entry) {
        selectionLocation = folderPath(selected.owner);
        selectedName = selected.owner->name(*selected.entry);
        selectedInode = selected.entry->inode;
        selectedFolder = bool(selected.entry->folder);
        selectedRegular = selected.entry->regular;
    }
}
bool ViewState::sameRoot(const Scan &s) const {
    return s.path == rootPath && s.device == device && s.root.inode == inode;
}
const Directory *ViewState::folder(const Scan &s) const {
    return sameRoot(s) ? findFolder(s.root, location) : &s.root;
}
Item ViewState::selection(const Scan &s) const {
    if (!sameRoot(s) || selectedName.empty()) return {};
    auto *owner = findFolder(s.root, selectionLocation, true);
    auto *entry = owner ? findEntry(*owner, selectedName) : nullptr;
    if (!entry || entry->inode != selectedInode || bool(entry->folder) != selectedFolder ||
        entry->regular != selectedRegular)
        return {};
    return {owner, entry};
}

std::string pathOf(const Scan &s, const Directory &dir, const Entry *e) {
    std::vector<const char *> parts;
    if (e) parts.push_back(dir.name(*e));
    for (auto *d = &dir; d->parent; d = d->parent) parts.push_back(d->parent->names.data() + d->nameOffset);
    auto path = s.path;
    for (auto it = parts.rbegin(); it != parts.rend(); ++it) {
        if (path.back() != '/') path += '/';
        path += *it;
    }
    return path;
}

namespace {
constexpr int folderFlags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW;
bool sameTime(timespec a, timespec b) {
    return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec;
}

// A scan can be much older than the action taken on a tile. Walk only the
// selected subtree, staying on the original volume and never following links.
bool matchesItem(const Scan &s, int parent, const Directory &dir, const Entry &item, const char *name,
                 Progress *progress) {
    if (!dir.fullyLocal(item)) return false;
    if (progress) {
        if (progress->cancel) return false;
        progress->entries.fetch_add(1, std::memory_order_relaxed);
    }
    struct stat st{};
    if (fstatat(parent, name, &st, AT_SYMLINK_NOFOLLOW) || uint64_t(st.st_dev) != s.device ||
        st.st_ino != item.inode || bool(S_ISDIR(st.st_mode)) != bool(item.folder) ||
        bool(S_ISREG(st.st_mode)) != item.regular || (st.st_flags & SF_DATALESS))
        return false;
    if (!item.folder) {
        if (st.st_nlink != (item.linked ? dir.linkCount(item) : 1) || st.st_mtime != item.modified ||
            st.st_mtimespec.tv_nsec != item.modifiedNanos)
            return false;
        const auto logical = s.sizeOf(item, Measure::Logical);
        // Secondary hard links contribute zero to the map.
        return !item.regular || (item.linked && !logical) || uint64_t(st.st_size) == logical;
    }
    auto &folder = *item.folder;
    int fd = openat(parent, name, folderFlags);
    if (fd < 0) return false;
    std::unique_ptr<DIR, decltype(&closedir)> stream(fdopendir(fd), closedir);
    if (!stream) {
        close(fd);
        return false;
    }
    struct stat now{};
    auto unchanged = [&] {
        return !fstat(fd, &now) && now.st_dev == st.st_dev && now.st_ino == st.st_ino &&
               sameTime(now.st_ctimespec, st.st_ctimespec);
    };
    if (!unchanged()) return false;
    std::unordered_map<std::string_view, const Entry *> remaining;
    remaining.reserve(folder.items.size());
    for (auto &child : folder.items) {
        if (progress && progress->cancel) return false;
        remaining.emplace(folder.name(child), &child);
    }
    for (;;) {
        errno = 0;
        auto *entry = readdir(stream.get());
        if (!entry) return !errno && remaining.empty() && unchanged();
        std::string_view child(entry->d_name);
        if (child == "." || child == "..") continue;
        auto found = remaining.find(child);
        if (found == remaining.end() || !matchesItem(s, fd, folder, *found->second, entry->d_name, progress))
            return false;
        remaining.erase(found);
    }
}

int openFolder(const ViewState &state, const FolderPath &path) {
    int fd = openScanDirectory(state.rootPath);
    struct stat st;
    auto matches = [&](uint64_t ino) {
        return fd >= 0 && fstat(fd, &st) == 0 && uint64_t(st.st_dev) == state.device && st.st_ino == ino;
    };
    bool ok = matches(state.inode);
    for (const auto &part : path) {
        if (!ok) break;
        int next = openat(fd, part.name.c_str(), folderFlags);
        close(fd);
        fd = next;
        ok = matches(part.inode);
    }
    if (!ok && fd >= 0) close(fd);
    return ok ? fd : -1;
}
}
bool ViewState::matchesFolder() const {
    LocalIO local;
    int fd = openFolder(*this, location);
    if (fd < 0) return false;
    close(fd);
    return true;
}
bool ViewState::matchesSelection() const {
    if (selectedName.empty()) return false;
    LocalIO local;
    int fd = openFolder(*this, selectionLocation);
    if (fd < 0) return false;
    struct stat st{};
    bool ok = !fstatat(fd, selectedName.c_str(), &st, AT_SYMLINK_NOFOLLOW) && uint64_t(st.st_dev) == device &&
              st.st_ino == selectedInode && bool(S_ISDIR(st.st_mode)) == selectedFolder &&
              bool(S_ISREG(st.st_mode)) == selectedRegular;
    close(fd);
    return ok;
}
bool stillMatches(const Scan &s, const Directory &dir, const Entry &item) {
    return ViewState(s, s.root, {&dir, &item}).matchesSelection();
}
bool unchangedForCleanup(const Scan &s, const Directory &dir, const Entry &item, Progress *progress) {
    LocalIO local;
    ViewState state(s, s.root, {&dir, &item});
    int fd = openFolder(state, state.selectionLocation);
    if (fd < 0) return false;
    bool ok = false;
    try {
        ok = matchesItem(s, fd, dir, item, state.selectedName.c_str(), progress);
    } catch (const std::exception &) {
        // A folder too large to verify must stay in place.
    }
    close(fd);
    return ok && state.matchesSelection() && !(progress && progress->cancel);
}

bool unchangedInTrash(const Scan &scan, const Directory &dir, const Entry &item, const char *path,
                      Progress *progress) {
    if (!path) return false;
    LocalIO local;
    std::string_view moved(path);
    auto slash = moved.rfind('/');
    if (slash == moved.npos || slash + 1 == moved.size()) return false;
    std::string parent(moved.substr(0, slash ? slash : 1));
    // The receipt names one item. Enumerating the Trash itself may be disallowed.
    int fd = open(parent.c_str(), O_SEARCH | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return false;
    bool ok = false;
    try {
        ok = matchesItem(scan, fd, dir, item, path + slash + 1, progress);
    } catch (const std::exception &) {
        // The caller will attempt to return an unverified item to its original folder.
    }
    close(fd);
    return ok && !(progress && progress->cancel);
}
}
