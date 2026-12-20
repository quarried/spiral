#pragma once
#include "spiral.hpp"
#include <string_view>
#include <thread>
#include <condition_variable>
#include <mutex>
#include <optional>
#include <unordered_set>

namespace spiral {
struct Item {
    const Directory *owner = nullptr;
    const Entry *entry = nullptr;
};
Item locate(const Scan &scan, std::string_view absolutePath, uint64_t inode);
struct ViewState {
    struct Part {
        std::string name;
        uint64_t inode;
    };
    std::vector<Part> location, selectionLocation;
    std::string rootPath, selectedName;
    uint64_t device = 0, inode = 0, selectedInode = 0;

    bool selectedFolder = false, selectedRegular = false;
    ViewState() = default;
    ViewState(const Scan &s, const Directory &dir, Item selection);
    bool sameRoot(const Scan &s) const;
    const Directory *folder(const Scan &s) const;
    Item selection(const Scan &s) const;
    bool matchesFolder() const;
    bool matchesSelection() const;
};
struct FileType {
    std::string suffix;
    uint64_t bytes = 0, count = 0;
    unsigned color = 0;
};
enum class Panel { Folder, Largest, Types };
std::string extension(std::string_view name);
constexpr size_t resultLimit = 1000;
constexpr auto searchHint =
    "Search this folder and its subfolders by name or initials. Use quotes for literal text. "
    "Combine ext:zip >100M older:90 -backup, kind:cache or path:Projects.";

struct MapFilter;
class Listing {
    using Ranges = std::vector<std::pair<size_t, size_t>>;
    using MapHits = std::unordered_map<const Directory *, Ranges>;
    struct Match {
        Item item;
        int64_t score;
    };
    struct Results {
        std::vector<Match> items;
        std::vector<FileType> types;
        MapHits hits;
        std::unordered_set<const Directory *> covered;
        uint64_t total = 0, bytes = 0;
        std::string error;
    };
    struct Request {
        const Directory *folder;
        Panel panel;
        std::shared_ptr<const MapFilter> filter;
        std::optional<std::string> suffix;
        uint64_t id;
    };
    const Directory *dir = nullptr;
    std::thread worker;
    std::mutex mutex;
    std::condition_variable changed;
    std::atomic<uint64_t> generation{0};
    std::optional<Request> request;
    std::optional<Results> completed;
    Results rows;
    MapHits typeHits;
    std::optional<std::string> mapSuffix;
    std::string query;
    std::shared_ptr<const MapFilter> filter;
    bool direct = false, waiting = false, mapWaiting = false, stopping = false;
    void run();
    void collect(const Request &, Results &);

  public:
    Panel panel = Panel::Folder;
    ~Listing() { clear(); }
    void clear();
    void begin(const Directory *folder, Panel mode, std::string search, std::string root = {});
    void highlight(const FileType &type);
    bool finishMap();
    bool finish();
    bool busy() const { return waiting; }
    bool indexingType() const { return mapWaiting; }
    size_t size() const;
    uint64_t count() const { return rows.total; }
    uint64_t bytes() const { return rows.bytes; }
    bool ranked() const;
    const std::string &error() const { return rows.error; }
    Item at(size_t row) const;
    std::string drill(const FileType &type) const;
    bool filtered() const { return !query.empty(); }
    bool matches(const Directory &owner, const Entry &entry) const;
    bool matches(const FileType &type, const Directory &owner, const Entry &entry) const;
    bool matchesTile(const Tile &tile, const FileType *type = nullptr) const;
    const FileType *type(size_t row) const;
    size_t indexOf(const Entry *e, const Directory *owner) const;
};
}
