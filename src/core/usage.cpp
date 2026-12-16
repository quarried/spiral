#include "usage.hpp"
#include "listing.hpp"
#include <algorithm>
#include <charconv>
#include <cstring>
#include <istream>
#include <ostream>
#include <stdexcept>

namespace spiral {
namespace {
constexpr std::string_view sizes = "Path,Kind,Allocated Bytes,";
constexpr std::string_view logicalSize = "Logical Bytes,";
constexpr std::string_view fields = "Enclosed Items,Modified Unix,Last Access Unix,Links,Unread";
constexpr size_t maxPath = 64 * 1024;
constexpr auto invalid = "Choose an unedited Spiral disk usage CSV for this folder.";

void check(Progress &progress) {
    if (progress.cancel) throw std::runtime_error("Cancelled");
}

template <class Visit> void walk(const Directory &dir, std::string &path, Progress &progress, Visit &visit) {
    check(progress);
    std::vector<const Entry *> order;
    order.reserve(dir.items.size());
    for (const auto &entry : dir.items) order.push_back(&entry);
    std::sort(order.begin(), order.end(),
              [&](const Entry *a, const Entry *b) { return std::strcmp(dir.name(*a), dir.name(*b)) < 0; });
    size_t prefix = path.size();
    for (const Entry *item : order) {
        check(progress);
        if (path.back() != '/') path += '/';
        path += dir.name(*item);
        visit(path, dir, *item);
        ++progress.entries;
        if (item->folder) walk(*item->folder, path, progress, visit);
        path.resize(prefix);
    }
}

// Treat the component separator as sorting before every filename character.
// A folder's descendants then come before its next sibling, even for "a" and "a-b".
int comparePath(std::string_view a, std::string_view b) {
    for (size_t i = 0; i < std::min(a.size(), b.size()); ++i) {
        auto x = static_cast<unsigned char>(a[i]), y = static_cast<unsigned char>(b[i]);
        if (x == y) continue;
        return x == '/' ? -1 : y == '/' ? 1 : int(x) - int(y);
    }
    return int(a.size()) - int(b.size());
}

void writeRow(std::ostream &out, std::string_view path, const char *kind, uint64_t allocated, uint64_t logical,
              uint64_t count, uint32_t modified, uint32_t accessed, uint32_t links, bool unread) {
    if (path.size() > maxPath) throw std::runtime_error("A path is too long to include in the report.");
    out.put('"');
    for (char ch : path) {
        if (ch == '"') out.put('"');
        out.put(ch);
    }
    out << "\"," << kind << ',' << allocated << ',' << logical << ',' << count << ',' << modified << ','
        << accessed << ',' << links << ',' << int(unread) << "\r\n";
    if (!out) throw std::runtime_error("Couldn’t write the disk usage report.");
}

struct Row {
    std::string path;
    uint64_t bytes = 0, count = 0;
    bool folder = false, unread = false;
};

// Parse only the format we emit, with bounded fields and quoted paths that may
// contain CR, LF, commas or quotes. CSV input is never used as a file operation.
class Reader {
    std::streambuf *input;
    std::string prefix, previous;
    uint64_t remaining = 0;
    bool includesLogical = false, compareLogical = false;

    int get() { return input->sbumpc(); }
    void expect(int expected) {
        if (get() != expected) throw std::runtime_error(invalid);
    }
    std::string field(char delimiter) {
        std::string text;
        for (int c = get(); c != delimiter; c = get()) {
            if (c < 0 || text.size() >= 20) throw std::runtime_error(invalid);
            text += char(c);
        }
        return text;
    }
    uint64_t number(char delimiter = ',') {
        std::string text = field(delimiter);
        uint64_t n;
        auto end = text.data() + text.size();
        auto parsed = std::from_chars(text.data(), end, n);
        if (parsed.ec != std::errc{} || parsed.ptr != end) throw std::runtime_error(invalid);
        return n;
    }
    Row read() {
        Row row;
        expect('"');
        for (;;) {
            int c = get();
            if (c == '"') {
                if (input->sgetc() != '"') break;
                get();
            }
            if (c <= 0 || row.path.size() >= maxPath) throw std::runtime_error(invalid);
            row.path += char(c);
        }
        expect(',');
        std::string type = field(',');
        row.folder = type == "Folder";
        if (!row.folder && type != "File" && type != "Other") throw std::runtime_error(invalid);
        row.bytes = number();
        if (includesLogical) {
            auto logical = number();
            if (compareLogical) row.bytes = logical;
        }
        row.count = number();
        number();
        number();
        number();
        row.unread = number('\r') != 0;
        expect('\n');
        return row;
    }

  public:
    Reader(std::istream &in, UsageReport &result) : input(in.rdbuf()) {
        if (!in) throw std::runtime_error("Couldn’t open the disk usage report.");
        for (char c : sizes) expect(c);
        includesLogical = input->sgetc() == logicalSize.front();
        compareLogical = result.measure == Measure::Logical;
        if (includesLogical) {
            for (char c : logicalSize) expect(c);
        } else if (compareLogical)
            throw std::runtime_error(
                "This report contains only sizes on disk. Select Size on Disk and compare again.");
        for (char c : fields) expect(c);
        expect('\r');
        expect('\n');
        Row root = read();
        if (!root.folder || root.path != result.root)
            throw std::runtime_error(
                "This report covers another folder. Open its folder in the map and try again.");
        result.before = root.bytes;
        result.partial |= root.unread;
        remaining = root.count;
        prefix = root.path == "/" ? "/" : root.path + "/";
    }
    bool next(Row &row) {
        if (!remaining) {
            if (input->sgetc() != std::char_traits<char>::eof()) throw std::runtime_error(invalid);
            return false;
        }
        --remaining;
        row = read();
        if (row.path.compare(0, prefix.size(), prefix) || comparePath(previous, row.path) >= 0)
            throw std::runtime_error(invalid);
        auto rest = std::string_view(row.path).substr(prefix.size());
        for (;;) {
            auto split = rest.find('/');
            auto part = rest.substr(0, split);
            if (part.empty() || part == "." || part == "..") throw std::runtime_error(invalid);
            if (split == std::string_view::npos) break;
            rest.remove_prefix(split + 1);
        }
        previous = row.path;
        return true;
    }
};

bool larger(const SpaceChange &a, const SpaceChange &b) {
    return a.difference() == b.difference() ? a.path < b.path : a.difference() > b.difference();
}

void record(UsageReport &report, bool folder, const std::string &path, uint64_t before, uint64_t after,
            uint64_t inode, ChangeKind kind) {
    auto &group = folder ? report.folders : report.files;
    ++group.total;
    auto &rows = group.largest;
    if (rows.size() == resultLimit) {
        auto diff = before > after ? before - after : after - before;
        if (diff < rows.front().difference() || (diff == rows.front().difference() && path >= rows.front().path))
            return;
        std::pop_heap(rows.begin(), rows.end(), larger);
        rows.pop_back();
    }
    rows.push_back({path, before, after, inode, kind});
    std::push_heap(rows.begin(), rows.end(), larger);
}
}

void writeUsage(std::ostream &out, const Scan &scan, const Directory &dir, Progress &progress) {
    check(progress);
    out << sizes << logicalSize << fields << "\r\n";
    std::string path = pathOf(scan, dir);
    writeRow(out, path, "Folder", scan.sizeOf(dir, Measure::Allocated), scan.sizeOf(dir, Measure::Logical),
             dir.descendants, dir.lastModified, dir.newest, 0, dir.unread || scan.skipped);
    auto row = [&](const std::string &name, const Directory &parent, const Entry &entry) {
        auto *folder = entry.folder.get();
        writeRow(out, name,
                 folder          ? "Folder"
                 : entry.regular ? "File"
                                 : "Other",
                 scan.sizeOf(entry, Measure::Allocated), scan.sizeOf(entry, Measure::Logical),
                 folder ? folder->descendants : 0, entry.modified, entry.accessed, parent.linkCount(entry),
                 folder && folder->unread);
    };
    walk(dir, path, progress, row);
    if (!out.flush()) throw std::runtime_error("Couldn’t finish the disk usage report.");
}

UsageReport compareUsage(std::istream &in, const Scan &scan, const Directory &dir, Progress &progress) {
    check(progress);
    UsageReport result;
    result.measure = scan.measure;
    result.root = pathOf(scan, dir);
    result.after = dir.bytes;
    result.partial = dir.unread || scan.skipped;
    Reader prior(in, result);
    Row old;
    bool more = prior.next(old);
    auto remove = [&] {
        check(progress);
        result.partial |= old.unread;
        record(result, old.folder, old.path, old.bytes, 0, 0, ChangeKind::Removed);
        more = prior.next(old);
    };
    auto compare = [&](const std::string &name, const Directory &, const Entry &item) {
        while (more && comparePath(old.path, name) < 0) remove();
        if (more && old.path == name && old.folder != bool(item.folder)) remove();
        result.partial |= item.folder && item.folder->unread;
        if (!more || old.path != name) {
            record(result, bool(item.folder), name, 0, item.bytes, item.inode, ChangeKind::Added);
            return;
        }
        result.partial |= old.unread;
        if (old.bytes != item.bytes)
            record(result, old.folder, name, old.bytes, item.bytes, item.inode,
                   old.bytes < item.bytes ? ChangeKind::Grew : ChangeKind::Shrank);
        more = prior.next(old);
    };
    auto path = result.root;
    walk(dir, path, progress, compare);
    while (more) remove();
    for (auto *group : {&result.files, &result.folders})
        std::sort_heap(group->largest.begin(), group->largest.end(), larger);
    return result;
}
}
