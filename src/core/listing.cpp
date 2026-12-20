#include "listing.hpp"
#include "match.hpp"
#include <algorithm>
#include <charconv>
#include <cstring>
#include <ctime>
#include <cctype>
#include <unordered_map>

namespace spiral {
namespace {
char lower(char c) {
    return c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c;
}

bool nonASCII(std::string_view value) {
    return std::any_of(value.begin(), value.end(), [](unsigned char c) { return c >= 128; });
}

bool contains(std::string_view name, std::string_view filter) {
    if (filter.empty()) return true;
    if (nonASCII(name)) return foldName(name).find(filter) != std::string::npos;
    return std::search(name.begin(), name.end(), filter.begin(), filter.end(),
                       [](char a, char b) { return lower(a) == b; }) != name.end();
}

bool sameExtension(std::string_view name, std::string_view suffix) {
    auto dot = name.rfind('.');
    auto value = dot == name.npos || !dot ? std::string_view{} : name.substr(dot + 1);
    if (nonASCII(value)) return foldName(value, false) == suffix;
    return value.size() == suffix.size() &&
           std::equal(value.begin(), value.end(), suffix.begin(), [](char a, char b) { return lower(a) == b; });
}

bool sizeThreshold(std::string_view value, uint64_t &bytes) {
    auto end = value.data() + value.size();
    auto parsed = std::from_chars(value.data(), end, bytes);
    if (parsed.ec != std::errc()) return false;
    std::string_view suffix(parsed.ptr, end - parsed.ptr);
    if (suffix.empty() || suffix == "b") return true;
    auto order = std::string_view("kmgtp").find(suffix.front());
    if (order == suffix.npos) return false;
    suffix.remove_prefix(1);
    if (!suffix.empty() && suffix != "b" && suffix != "ib") return false;
    uint64_t scale = suffix == "ib" ? 1024 : 1000;
    for (size_t i = 0; i <= order; ++i) {
        if (bytes > UINT64_MAX / scale) return false;
        bytes *= scale;
    }
    return true;
}

struct Term {
    enum Op { Name, Extension, Larger, Smaller, Modified, Older, Used, Path, Kind } op = Name;
    std::string value;
    uint64_t number = 0;
    bool exclude = false;
    explicit Term(std::string token, uint64_t now, bool literal) {
        if (literal) {
            value = foldName(token);
            return;
        }
        exclude = token.size() > 1 && token.front() == '-';
        if (exclude) token.erase(0, 1);
        if ((token.front() == '>' || token.front() == '<') &&
            sizeThreshold(foldName(std::string_view(token).substr(1)), number)) {
            op = token.front() == '>' ? Larger : Smaller;
            return;
        }
        auto split = token.find(':');
        if (split != token.npos) {
            auto key = foldName(token.substr(0, split));
            value = token.substr(split + 1);
            if (key == "ext")
                op = Extension;
            else if (key == "kind")
                op = Kind;
            else if (key == "path")
                op = Path;
            else if (key == "modified" || key == "used" || key == "older") {
                uint64_t days = 0;
                auto end = value.data() + value.size();
                auto parsed = std::from_chars(value.data(), end, days);
                if (parsed.ec == std::errc() && parsed.ptr == end && days > 0 && days <= 36500) {
                    op = key == "used" ? Used : key == "older" ? Older : Modified;
                    number = now - std::min(now, days * 86400);
                }
            }
        }
        if (op == Name) value = std::move(token);
        value = foldName(value, op != Extension);
    }
    bool matches(const Directory &dir, const Entry &e, std::string_view root) const {
        switch (op) {
        case Name:
            return contains(dir.name(e), value);
        case Extension:
            return !e.folder && sameExtension(dir.name(e), value);
        case Larger:
            return !e.folder && e.bytes > number;
        case Smaller:
            return !e.folder && e.bytes < number;
        case Modified:
            return e.modified && e.modified >= number;
        case Older:
            return e.modified && e.modified < number;
        case Used:
            return e.accessed && e.accessed >= number;
        case Path:
            if (value.find('/') != value.npos) {
                std::string path = dir.name(e);
                for (auto *d = &dir; d->parent; d = d->parent)
                    path.insert(0, "/").insert(0, d->parent->names.data() + d->nameOffset);
                if (!root.empty()) {
                    if (root.back() != '/') path.insert(0, "/");
                    path.insert(0, root);
                }
                return contains(path, value);
            }
            if (contains(dir.name(e), value) || contains(root, value)) return true;
            for (auto *d = &dir; d->parent; d = d->parent)
                if (contains(d->parent->names.data() + d->nameOffset, value)) return true;
            return false;
        case Kind:
            if (value == "file") return e.regular;
            if (value == "folder") return bool(e.folder);
            if (value == "link") return e.linked;
            if (value == "unread") return e.folder && (e.folder->unread || e.folder->missed);
            if (value == "cloud") return dir.isOffline(e);
            if (value == "hidden") return *dir.name(e) == '.';
            if (value == "empty")
                return e.folder ? !e.folder->skipped && e.folder->items.empty()
                                : !e.bytes && !e.otherBytes && !e.linked && !dir.isOffline(e);
            auto group = e.folder ? e.folder->cleanup : dir.cleanup;
            return (value == "cache" && group == CleanupGroup::Cache) ||
                   (value == "logs" && group == CleanupGroup::Logs) ||
                   (value == "build" && group == CleanupGroup::Build) ||
                   (value == "dependencies" && group == CleanupGroup::Dependencies);
        }
    }
};
}

// The worker collecting rows and the map drawing highlights must agree,
// including on the cutoff time for relative dates.
struct MapFilter {
    std::vector<Term> terms;
    std::vector<std::string> words;
    std::string root;
    bool hasSuffix = false;
    MapFilter(std::string_view query, std::string root) : root(std::move(root)) {
        auto now = std::time(nullptr);
        bool quoted = false, literal = false;
        std::string token;
        auto finish = [&] {
            if (!token.empty()) {
                Term term(std::move(token), now, literal);
                if (term.op == Term::Extension && !term.exclude) hasSuffix = true;
                if (term.op == Term::Name && !term.exclude && !literal)
                    words.push_back(std::move(term.value));
                else
                    terms.push_back(std::move(term));
                token.clear();
            }
            literal = false;
        };
        for (size_t i = 0; i < query.size(); ++i) {
            char c = query[i];
            if (c == '"') {
                if (token.empty()) literal = true;
                quoted = !quoted;
            } else if (quoted && c == '\\' && i + 1 < query.size() &&
                       (query[i + 1] == '"' || query[i + 1] == '\\'))
                token += query[++i];
            else if (!quoted && std::isspace(static_cast<unsigned char>(c)))
                finish();
            else
                token += c;
        }
        finish();
    }
    bool empty() const { return terms.empty() && words.empty(); }
    int64_t score(const Directory &d, const Entry &e) const {
        for (const auto &term : terms)
            if (term.matches(d, e, root) == term.exclude) return 0;
        return words.empty() ? 1 : nameScore(words, d.name(e));
    }
};

namespace {
std::string extensionTerm(const std::string &suffix) {
    bool quoted = std::any_of(suffix.begin(), suffix.end(),
                              [](unsigned char c) { return std::isspace(c) || c == '"' || c == '\\'; });
    if (!quoted) return "ext:" + suffix;
    std::string result = "ext:\"";
    for (char c : suffix) {
        if (c == '"' || c == '\\') result += '\\';
        result += c;
    }
    return result + '"';
}
bool bigger(Item a, Item b) {
    if (a.entry->bytes != b.entry->bytes) return a.entry->bytes > b.entry->bytes;
    int names = std::strcmp(a.owner->name(*a.entry), b.owner->name(*b.entry));
    if (names) return names < 0;
    return a.owner->inode < b.owner->inode;
}
}

std::string extension(std::string_view name) {
    const auto dot = name.rfind('.');
    if (dot == name.npos || !dot) return {};
    return foldName(name.substr(dot + 1), false);
}

bool Listing::ranked() const {
    return panel == Panel::Folder && filter && !filter->words.empty();
}
bool Listing::matches(const Directory &owner, const Entry &entry) const {
    return !filter || filter->score(owner, entry);
}
bool Listing::matches(const FileType &type, const Directory &owner, const Entry &entry) const {
    return !entry.folder && sameExtension(owner.name(entry), type.suffix) && matches(owner, entry);
}
bool Listing::matchesTile(const Tile &tile, const FileType *type) const {
    if (!type && !filtered()) return true;
    const bool indexed = type ? mapSuffix == type->suffix && !mapWaiting : !waiting && rows.error.empty();
    if (indexed) {
        if (!type && !rows.covered.empty())
            for (auto *d = tile.owner; d && d != dir; d = d->parent)
                if (rows.covered.count(d)) return true;
        auto &hits = type ? typeHits : rows.hits;
        auto found = hits.find(tile.owner);
        if (found == hits.end()) return false;
        auto &ranges = found->second;
        auto first = tile.entry ? size_t(tile.entry - tile.owner->items.data()) : tile.first;
        auto after = first + (tile.entry ? 1 : tile.count);
        auto range =
            std::partition_point(ranges.begin(), ranges.end(), [&](const auto &r) { return r.second <= first; });
        return range != ranges.end() && range->first < after;
    }
    return tile.entry &&
           (type ? matches(*type, *tile.owner, *tile.entry)
                 : (!tile.entry->folder || panel == Panel::Folder) && matches(*tile.owner, *tile.entry));
}
std::string Listing::drill(const FileType &type) const {
    if (filter && filter->hasSuffix) return query;
    return (query.empty() ? "" : query + " ") + extensionTerm(type.suffix);
}

void Listing::clear() {
    if (worker.joinable()) {
        {
            std::lock_guard lock(mutex);
            ++generation;
            stopping = true;
            request.reset();
        }
        changed.notify_one();
        worker.join();
        stopping = false;
    }
    dir = nullptr;
    filter.reset();
    query.clear();
    direct = waiting = mapWaiting = false;
    typeHits.clear();
    mapSuffix.reset();
    completed.reset();
    rows = {};
}

void Listing::begin(const Directory *folder, Panel mode, std::string search, std::string root) {
    panel = mode;
    if (!folder) return clear();
    dir = folder;
    rows = {};
    typeHits.clear();
    mapSuffix.reset();
    mapWaiting = false;
    query = std::move(search);
    std::transform(query.begin(), query.end(), query.begin(), lower);
    filter = std::make_shared<MapFilter>(query, std::move(root));
    if (filter->empty()) query.clear();
    direct = panel == Panel::Folder && query.empty();
    waiting = !direct;
    if (direct) {
        rows.total = dir->items.size();
        rows.bytes = dir->bytes;
    }
    if (!worker.joinable()) {
        if (direct) return;
        try {
            worker = std::thread(&Listing::run, this);
        } catch (const std::exception &e) {
            rows.error = e.what();
            waiting = false;
            return;
        }
    }
    {
        std::lock_guard lock(mutex);
        auto id = ++generation;
        completed.reset();
        request.reset();
        if (waiting) request = Request{dir, mode, filter, {}, id};
    }
    if (waiting) changed.notify_one();
}

void Listing::highlight(const FileType &type) {
    if (!dir || !worker.joinable() || waiting || mapSuffix == type.suffix) return;
    std::lock_guard lock(mutex);
    mapSuffix = type.suffix;
    typeHits.clear();
    mapWaiting = true;
    completed.reset();
    request = Request{dir, panel, filter, type.suffix, ++generation};
    changed.notify_one();
}

void Listing::run() {
    std::unique_lock lock(mutex);
    for (;;) {
        changed.wait(lock, [&] { return stopping || request.has_value(); });
        if (stopping) return;
        auto work = std::move(*request);
        request.reset();
        lock.unlock();
        Results results;
        try {
            collect(work, results);
        } catch (const std::exception &e) {
            results = {};
            results.error = e.what();
        }
        lock.lock();
        if (work.id == generation) completed = std::move(results);
    }
}

void Listing::collect(const Request &job, Results &pending) {
    auto canceled = [&] { return generation.load(std::memory_order_relaxed) != job.id; };
    std::unordered_map<std::string, size_t> groups;
    // A search can match both a folder and the files beneath it. Include
    // each byte in the summary just once, even beyond the visible row limit.
    struct Frame {
        const Directory *dir;
        size_t index = 0;
        bool counted = false, covered = false, matched = false;
    };
    std::vector<Frame> stack{{job.folder}};
    const bool indexMap = job.suffix || !job.filter->empty();
    auto mark = [&](Frame &f, size_t i) {
        f.matched = true;
        if (f.covered || !indexMap) return;
        auto &ranges = pending.hits[f.dir];
        if (!ranges.empty() && ranges.back().second == i)
            ++ranges.back().second;
        else if (ranges.empty() || ranges.back().second <= i)
            ranges.emplace_back(i, i + 1);
    };
    auto better = [](const Match &a, const Match &b) {
        return a.score != b.score ? a.score > b.score : bigger(a.item, b.item);
    };
    auto &matches = pending.items;
    const auto now = std::time(nullptr);
    while (!stack.empty() && !canceled()) {
        auto &frame = stack.back();
        auto *d = frame.dir;
        if (frame.index == d->items.size()) {
            bool hit = frame.matched;
            stack.pop_back();
            if (hit && !stack.empty()) mark(stack.back(), stack.back().index - 1);
            continue;
        }
        auto i = frame.index++;
        const auto &e = d->items[i];
        bool eligible = !e.folder || job.panel == Panel::Folder;
        if (eligible && job.suffix) eligible = !e.folder && sameExtension(d->name(e), *job.suffix);
        auto rank = eligible ? job.filter->score(*d, e) : 0;
        if (rank) mark(frame, i);
        if (rank && !job.suffix) {
            ++pending.total;
            if (!frame.counted) pending.bytes += e.bytes;
            if (job.panel == Panel::Types) {
                auto suffix = extension(d->name(e));
                const auto [it, inserted] = groups.try_emplace(suffix, pending.types.size());
                if (groups.size() > 65536) {
                    pending = {};
                    pending.error = "Too many extensions. Narrow the search.";
                    return;
                }
                if (inserted)
                    pending.types.push_back({std::move(suffix), 0, 0, colorOf(*d, e, Overlay::Kind, now)});
                auto &group = pending.types[it->second];
                group.bytes += e.bytes;
                ++group.count;
            } else {
                const Match item{{d, &e}, job.panel == Panel::Folder ? rank : 1};
                if (matches.size() < resultLimit || better(item, matches.front())) {
                    if (matches.size() == resultLimit) {
                        std::pop_heap(matches.begin(), matches.end(), better);
                        matches.pop_back();
                    }
                    matches.push_back(item);
                    std::push_heap(matches.begin(), matches.end(), better);
                }
            }
        }
        if (e.folder) {
            bool covered = frame.covered || rank;
            if (covered && !frame.covered) pending.covered.insert(e.folder.get());
            stack.push_back({e.folder.get(), 0, frame.counted || rank, covered});
        }
    }
    if (canceled()) return;
    std::sort_heap(matches.begin(), matches.end(), better);
    std::sort(pending.types.begin(), pending.types.end(), [](const FileType &a, const FileType &b) {
        return a.bytes != b.bytes ? a.bytes > b.bytes : a.suffix < b.suffix;
    });
}

bool Listing::finish() {
    if (!waiting) return false;
    std::lock_guard lock(mutex);
    if (!completed) return false;
    rows = std::move(*completed);
    completed.reset();
    waiting = false;
    return true;
}

bool Listing::finishMap() {
    if (!mapWaiting) return false;
    std::lock_guard lock(mutex);
    if (!completed) return false;
    if (!completed->error.empty()) mapSuffix.reset();
    typeHits = std::move(completed->hits);
    completed.reset();
    mapWaiting = false;
    return true;
}

size_t Listing::size() const {
    if (direct) return dir->items.size();
    return panel == Panel::Types ? rows.types.size() : rows.items.size();
}
Item Listing::at(size_t i) const {
    if (direct && i < size()) return {dir, &dir->items[i]};
    return i < rows.items.size() ? rows.items[i].item : Item{};
}
const FileType *Listing::type(size_t i) const {
    return i < rows.types.size() ? &rows.types[i] : nullptr;
}
size_t Listing::indexOf(const Entry *entry, const Directory *owner) const {
    if (!entry) return size();
    if (direct && dir == owner) return entry - dir->items.data();
    for (size_t i = 0; i < rows.items.size(); ++i)
        if (rows.items[i].item.entry == entry) return i;
    return size();
}
}
