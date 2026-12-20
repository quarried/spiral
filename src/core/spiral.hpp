#pragma once

#include <atomic>
#include <cstdint>
#include <iterator>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace spiral {
struct Directory;
enum class CleanupGroup : uint8_t { None, Cache, Dependencies, Build, Logs, Protected };
enum class Measure { Allocated, Logical };
struct Entry {
    // The map and its prefix sums use the active measure. Retain the other
    // size so changing the measure doesn't need to read the disk again.
    uint64_t bytes = 0, otherBytes = 0, inode = 0, end = 0;
    uint32_t accessed = 0, modified = 0;
    std::unique_ptr<Directory> folder;
    uint32_t nameOffset = 0;
    uint32_t modifiedNanos : 30;
    bool linked : 1, regular : 1;
    Entry() : modifiedNanos(0), linked(false), regular(true) {}
};
struct Directory {
    Directory() = default;
    Directory(const Directory &) = delete;
    Directory &operator=(const Directory &) = delete;
    Directory *parent = nullptr;
    size_t nameOffset = 0;
    uint64_t inode = 0, bytes = 0, otherBytes = 0, descendants = 0;
    uint64_t skipped = 0, cloudOnly = 0;
    uint32_t newest = 0, lastModified = 0, missed = 0;
    std::vector<char> names;
    std::vector<Entry> items;
    // Hard links and cloud placeholders need extra metadata. Keep it out of
    // the per-entry footprint for the millions of ordinary files.
    struct Metadata {
        uint32_t links;
        bool offline;
    };
    using Extras = std::unordered_map<uint64_t, Metadata>;
    std::unique_ptr<Extras> extras;
    uint32_t linkCount(const Entry &entry) const { return entry.linked ? extras->at(entry.inode).links : 0; }
    bool isOffline(const Entry &entry) const {
        if (entry.folder) return entry.folder->offline;
        if (!extras) return false;
        auto it = extras->find(entry.inode);
        return it != extras->end() && it->second.offline;
    }
    bool fullyLocal(const Entry &entry) const {
        return entry.folder ? !entry.folder->skipped && !entry.folder->cloudOnly : !isOffline(entry);
    }
    bool hasLinks = false, unread = false, offline = false;
    CleanupGroup cleanup = CleanupGroup::None;
    uint8_t band = 0;
    const char *name(const Entry &e) const { return names.data() + e.nameOffset; }
};
CleanupGroup classify(std::string_view path, CleanupGroup inherited);
CleanupGroup rootGroup(std::string_view path);
struct Progress {
    std::atomic<bool> cancel{false};
    std::atomic<uint64_t> entries{0}, skipped{0};
    enum class Stage { Preparing, Volume, Folders, Changes, Mapping };
    std::atomic<Stage> stage{Stage::Preparing};
    std::atomic<uint64_t> completed{0}, total{0};

    bool requestCancel() {
        auto expected = Commit::Pending;
        if (!commit.compare_exchange_strong(expected, Commit::Canceled) && expected == Commit::Writing)
            return false;
        cancel = true;
        return true;
    }
    bool beginCommit() {
        auto expected = Commit::Pending;
        return !cancel && commit.compare_exchange_strong(expected, Commit::Writing);
    }
    bool committed() const { return commit == Commit::Writing; }

  private:
    enum class Commit { Pending, Canceled, Writing };
    std::atomic<Commit> commit{Commit::Pending};
};
class Journal;
struct VolumeSpace {
    uint64_t capacity = 0, available = 0;
};
VolumeSpace volumeSpace(const char *path);
int openScanDirectory(const std::string &path);
struct Scan {
    std::shared_ptr<Journal> journal;
    bool needsFullScan = false;
    uint64_t skipped = 0;
    std::string strategy;
    std::string path, error;
    uint64_t device = 0;
    VolumeSpace volume;
    Measure measure = Measure::Allocated;
    template <class T> uint64_t sizeOf(const T &item, Measure requested) const {
        return requested == measure ? item.bytes : item.otherBytes;
    }
    Directory root;
};
std::unique_ptr<Scan> scan(const std::string &absolutePath, Progress &progress, unsigned workers = 0,
                           Measure measure = Measure::Allocated);
void changeMeasure(Scan &scan, Measure measure);
std::shared_ptr<Scan> reindex(std::shared_ptr<Scan> previous, Progress &progress, unsigned workers = 0,
                              const std::vector<std::string> &changedFolders = {});
std::unique_ptr<Directory> removeEntry(Directory &owner, const Entry *item);
std::string logPath();
void logEvent(bool enabled, const std::string &event, const std::string &detail);
std::string pathOf(const Scan &s, const Directory &dir, const Entry *item = nullptr);
bool stillMatches(const Scan &s, const Directory &dir, const Entry &item);
bool unchangedForCleanup(const Scan &s, const Directory &dir, const Entry &item, Progress *progress = nullptr);
bool unchangedInTrash(const Scan &scan, const Directory &dir, const Entry &item, const char *path,
                      Progress *progress);
inline bool containsLinks(const Entry &e) {
    return e.linked || (e.folder && e.folder->hasLinks);
}

struct Rect {
    double x, y, w, h;
};
struct Tile {
    Rect rect;
    const Directory *owner;
    const Entry *entry;
    bool header;
    uint32_t count = 1, first = 0;
    uint64_t bytes() const;
};
enum class Overlay { Kind, LastUsed, Cleanup, Folder, Size, Modified };
struct Palette {
    const char *key, *title, *help;
};
inline constexpr Palette palettes[] = {
    {"kind", "File Type", "Group files by extension."},
    {"access", "Last Access", "Warmer colors show older access times. Some disks rarely update these dates."},
    {"cleanup", "Cleanup Hints",
     "Review caches, build output, dependencies and older temporary files before removal."},
    {"folder", "Folder", "Each folder in this view gives its color to all its contents."},
    {"size", "Size", "Warmer colors show larger items in the current measure."},
    {"modified", "Last Modified", "Warmer colors show older files. Folders use the newest file inside."},
};
inline const Palette &palette(Overlay mode) {
    return palettes[static_cast<size_t>(mode)];
}
unsigned colorOf(const Directory &dir, const Entry &e, Overlay mode, int64_t now, const Directory *view = nullptr);
struct Settings {
    unsigned workers = 0;
    Overlay overlay = Overlay::Kind;
    bool logging = false;
};
std::string overlayHint(const Directory &dir, const Entry &e, Overlay mode, int64_t now,
                        const Directory *view = nullptr);
std::vector<Tile> layout(const Directory &dir, Rect bounds);
class HitIndex {
    Rect bounds{};
    double cell = 48;
    size_t column(double x) const;
    size_t row(double y) const;
    size_t columns = 0, rows = 0;
    std::vector<std::vector<unsigned>> bins;

  public:
    void build(const std::vector<Tile> &tiles, Rect rect);
    const Tile *at(const std::vector<Tile> &tiles, double x, double y) const;
};
}
