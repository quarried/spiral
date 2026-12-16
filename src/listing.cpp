#include "listing.hpp"
#include <algorithm>
#include <charconv>
#include <cstring>
#include <ctime>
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

struct Filter {
    std::string_view text, suffix;
    uint64_t threshold = 0;
    bool hasSuffix = false, bySize = false;
    explicit Filter(std::string_view q) {
        auto pos = q.substr(0, 4) == "ext:" ? q.npos : q.find(" ext:");
        if (pos != q.npos) {
            hasSuffix = true;
            suffix = q.substr(pos + 5);
            q = q.substr(0, pos);
        } else if (q.substr(0, 4) == "ext:") {
            hasSuffix = true;
            suffix = q.substr(4);
            q = {};
        }
        text = q;
        if (q.size() > 1 && q.front() == '>') {
            const char *end = q.data() + q.size();
            auto parsed = std::from_chars(q.data() + 1, end, threshold);
            if (parsed.ec != std::errc()) return;
            if (parsed.ptr != end) {
                auto unit = std::string_view("kmgt").find(*parsed.ptr);
                if (unit == q.npos || parsed.ptr + 1 != end) return;
                for (size_t i = 0; i <= unit; ++i) {
                    if (threshold > UINT64_MAX / 1000) return;
                    threshold *= 1000;
                }
            }
            bySize = true;
        }
    }
    bool matches(const Directory &d, const Entry &e) const {
        if (hasSuffix && (e.folder || extension(d.name(e)) != suffix)) return false;
        if (bySize) return !e.folder && e.bytes > threshold;
        return text.empty() || contains(d.name(e), text);
    }
};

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

bool Listing::matches(const FileType &type, const Directory &owner, const Entry &entry) const {
    return !entry.folder && extension(owner.name(entry)) == type.suffix && Filter(query).matches(owner, entry);
}
std::string Listing::drill(const FileType &type) const {
    if (Filter(query).hasSuffix) return query;
    return (query.empty() ? "" : query + " ") + "ext:" + type.suffix;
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
        if (waiting) request = Request{dir, mode, query, id};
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
    Filter filter(job.query);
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
            if (!filter.matches(*d, e)) continue;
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
