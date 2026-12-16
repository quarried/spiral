#include "listing.hpp"
#include <algorithm>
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

bool stillMatches(const Scan &s, const Directory &dir, const Entry &item) {
    std::vector<const Directory *> chain;
    for (auto *d = &dir; d->parent; d = d->parent) chain.push_back(d);
    int flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW;
    int fd = open(s.path.c_str(), flags);
    struct stat st;
    auto matches = [&](uint64_t ino) {
        return fd >= 0 && fstat(fd, &st) == 0 && uint64_t(st.st_dev) == s.device && st.st_ino == ino;
    };
    bool ok = matches(s.root.inode);
    for (auto it = chain.rbegin(); ok && it != chain.rend(); ++it) {
        auto *d = *it;
        int next = openat(fd, d->parent->names.data() + d->nameOffset, flags);
        close(fd);
        fd = next;
        ok = matches(d->inode);
    }
    ok = ok && fstatat(fd, dir.name(item), &st, AT_SYMLINK_NOFOLLOW) == 0 && uint64_t(st.st_dev) == s.device &&
         st.st_ino == item.inode && bool(S_ISDIR(st.st_mode)) == bool(item.folder) &&
         bool(S_ISREG(st.st_mode)) == item.regular;
    if (fd >= 0) close(fd);
    return ok;
}
}
