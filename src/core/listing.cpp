#include "listing.hpp"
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

bool contains(std::string_view name, std::string_view filter) {
    return std::search(name.begin(), name.end(), filter.begin(), filter.end(),
                       [](char a, char b) { return lower(a) == b; }) != name.end() ||
           filter.empty();
}

bool sameExtension(std::string_view name, std::string_view suffix) {
    auto dot = name.rfind('.');
    auto value = dot == name.npos || !dot ? std::string_view{} : name.substr(dot + 1);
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
    explicit Term(std::string token, uint64_t now) {
        exclude = token.size() > 1 && token.front() == '-';
        if (exclude) token.erase(0, 1);
        if ((token.front() == '>' || token.front() == '<') &&
            sizeThreshold(std::string_view(token).substr(1), number)) {
            op = token.front() == '>' ? Larger : Smaller;
            return;
        }
        auto split = token.find(':');
        if (split != token.npos) {
            auto key = token.substr(0, split);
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
    }
    bool matches(const Directory &dir, const Entry &e) const {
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
            if (contains(dir.name(e), value)) return true;
            if (value.find('/') != value.npos) {
                std::string path = dir.name(e);
                for (auto *d = &dir; d->parent; d = d->parent)
                    path.insert(0, "/").insert(0, d->parent->names.data() + d->nameOffset);
                return contains(path, value);
            }
            for (auto *d = &dir; d->parent; d = d->parent)
                if (contains(d->parent->names.data() + d->nameOffset, value)) return true;
            return false;
        case Kind:
            if (value == "file") return e.regular;
            if (value == "folder") return bool(e.folder);
            if (value == "link") return e.linked;
            if (value == "hidden") return *dir.name(e) == '.';
            if (value == "empty")
                return e.folder ? !e.folder->unread && e.folder->items.empty()
                                : !e.bytes && !e.otherBytes && !e.linked;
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
    bool hasSuffix = false;
    explicit MapFilter(std::string_view query) {
        auto now = std::time(nullptr);
        bool quoted = false;
        std::string token;
        auto finish = [&] {
            if (token.empty()) return;
            auto &term = terms.emplace_back(std::move(token), now);
            if (term.op == Term::Extension && !term.exclude) hasSuffix = true;
            token.clear();
        };
        for (size_t i = 0; i < query.size(); ++i) {
            char c = query[i];
            if (c == '"')
                quoted = !quoted;
            else if (quoted && c == '\\' && i + 1 < query.size() && (query[i + 1] == '"' || query[i + 1] == '\\'))
                token += query[++i];
            else if (!quoted && std::isspace(static_cast<unsigned char>(c)))
                finish();
            else
                token += c;
        }
        finish();
    }
    bool matches(const Directory &d, const Entry &e) const {
        for (auto &term : terms)
            if (term.matches(d, e) == term.exclude) return false;
        return true;
    }
};

namespace {
std::string extensionTerm(const std::string &suffix) {
    if (suffix.find_first_of(" \t\r\n\"\\") == suffix.npos) return "ext:" + suffix;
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
    std::string result(name.substr(dot + 1));
    std::transform(result.begin(), result.end(), result.begin(), lower);
    return result;
}

bool Listing::matches(const Directory &owner, const Entry &entry) const {
    return !filter || filter->matches(owner, entry);
}
bool Listing::matches(const FileType &type, const Directory &owner, const Entry &entry) const {
    return !entry.folder && sameExtension(owner.name(entry), type.suffix) && matches(owner, entry);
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
    direct = waiting = false;
    completed.reset();
    rows = {};
}

void Listing::begin(const Directory *folder, Panel mode, std::string search) {
    panel = mode;
    if (!folder) return clear();
    dir = folder;
    rows = {};
    query = std::move(search);
    std::transform(query.begin(), query.end(), query.begin(), lower);
    filter = std::make_shared<MapFilter>(query);
    direct = panel == Panel::Folder && query.empty();
    waiting = !direct;
    if (direct) rows.total = dir->items.size();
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
        if (waiting) request = Request{dir, mode, filter, id};
    }
    if (waiting) changed.notify_one();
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
    std::vector<const Directory *> stack{job.folder};
    auto &matches = pending.items;
    const auto now = std::time(nullptr);
    while (!stack.empty() && !canceled()) {
        const auto *d = stack.back();
        stack.pop_back();
        for (const auto &e : d->items) {
            if (canceled()) return;
            if (e.folder) {
                stack.push_back(e.folder.get());
                if (job.panel != Panel::Folder) continue;
            }
            if (!job.filter->matches(*d, e)) continue;
            ++pending.total;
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
                const Item item{d, &e};
                if (matches.size() == resultLimit) {
                    if (!bigger(item, matches.front())) continue;
                    std::pop_heap(matches.begin(), matches.end(), bigger);
                    matches.pop_back();
                }
                matches.push_back(item);
                std::push_heap(matches.begin(), matches.end(), bigger);
            }
        }
    }
    if (canceled()) return;
    std::sort_heap(matches.begin(), matches.end(), bigger);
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

size_t Listing::size() const {
    if (direct) return dir->items.size();
    return panel == Panel::Types ? rows.types.size() : rows.items.size();
}
Item Listing::at(size_t i) const {
    if (direct && i < size()) return {dir, &dir->items[i]};
    return i < rows.items.size() ? rows.items[i] : Item{};
}
const FileType *Listing::type(size_t i) const {
    return i < rows.types.size() ? &rows.types[i] : nullptr;
}
size_t Listing::indexOf(const Entry *entry, const Directory *owner) const {
    if (!entry) return size();
    if (direct && dir == owner) return entry - dir->items.data();
    for (size_t i = 0; i < rows.items.size(); ++i)
        if (rows.items[i].entry == entry) return i;
    return size();
}
}
