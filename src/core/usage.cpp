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
constexpr std::string_view directField = ",Direct Unread";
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
              uint64_t count, uint32_t modified, uint32_t accessed, uint32_t links, bool unread,
              bool directUnread) {
    if (path.size() > maxPath) throw std::runtime_error("A path is too long to include in the report.");
    out.put('"');
    for (char ch : path) {
        if (ch == '"') out.put('"');
        out.put(ch);
    }
    out << "\"," << kind << ',' << allocated << ',' << logical << ',' << count << ',' << modified << ','
        << accessed << ',' << links << ',' << int(unread) << ',' << int(directUnread) << "\r\n";
    if (!out) throw std::runtime_error("Couldn’t write the disk usage report.");
}

enum class RowKind { Folder, File, Other };

struct Row {
    std::string path;
    uint64_t bytes = 0, count = 0;
    RowKind kind = RowKind::Other;
    bool unread = false, directUnread = false;
    bool folder() const { return kind == RowKind::Folder; }
};

// Parse only the format we emit, with bounded fields and quoted paths that may
// contain CR, LF, commas or quotes. CSV input is never used as a file operation.
class Reader {
    std::streambuf *input;
    std::string prefix, previous;
    struct Subtree {
        size_t length;
        uint64_t remainingAfter;
    };
    std::vector<Subtree> parents;
    uint64_t remaining = 0;
    bool includesLogical = false, compareLogical = false, directCoverage = false;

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
        if (type == "Folder")
            row.kind = RowKind::Folder;
        else if (type == "File")
            row.kind = RowKind::File;
        else if (type != "Other")
            throw std::runtime_error(invalid);
        row.bytes = number();
        if (includesLogical) {
            auto logical = number();
            if (compareLogical) row.bytes = logical;
        }
        row.count = number();
        number();
        number();
        number();
        row.unread = number(directCoverage ? ',' : '\r') != 0;
        row.directUnread = directCoverage ? number('\r') != 0 : row.unread;
        if (row.directUnread && !row.unread) throw std::runtime_error(invalid);
        expect('\n');
        return row;
    }

  public:
    bool rootUnread = false;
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
        directCoverage = input->sgetc() == ',';
        if (directCoverage)
            for (char c : directField) expect(c);
        expect('\r');
        expect('\n');
        Row root = read();
        if (!root.folder() || root.path != result.root)
            throw std::runtime_error(
                "This report covers another folder. Open its folder in the map and try again.");
        result.before = root.bytes;
        result.partial |= root.unread;
        rootUnread = root.directUnread;
        remaining = root.count;
        prefix = root.path == "/" ? "/" : root.path + "/";
    }
    bool next(Row &row) {
        if (!remaining) {
            if (input->sgetc() != std::char_traits<char>::eof()) throw std::runtime_error(invalid);
            return false;
        }
        while (!parents.empty() && parents.back().remainingAfter == remaining) parents.pop_back();
        --remaining;
        row = read();
        if (row.path.compare(0, prefix.size(), prefix) || comparePath(previous, row.path) >= 0)
            throw std::runtime_error(invalid);
        // Rows are in preorder. Each folder must contain exactly its declared
        // descendants, and the previous path still carries their parent prefix.
        auto slash = row.path.rfind('/');
        auto name = std::string_view(row.path).substr(slash + 1);
        if (name.empty() || name == "." || name == "..") throw std::runtime_error(invalid);
        if (parents.empty() ? slash + 1 != prefix.size()
                            : slash != parents.back().length || row.path.compare(0, slash, previous, 0, slash))
            throw std::runtime_error(invalid);
        if (row.count) {
            if (!row.folder() || row.count > remaining - (parents.empty() ? 0 : parents.back().remainingAfter))
                throw std::runtime_error(invalid);
            parents.push_back({row.path.size(), remaining - row.count});
        }
        previous = row.path;
        return true;
    }
};

// Keep only the directory ancestry needed to classify missing entries.
struct Coverage {
    struct Folder {
        std::string path;
        bool incomplete;
    };
    std::vector<Folder> ancestors;

    bool unknown(std::string_view path) {
        while (!ancestors.empty()) {
            const auto &parent = ancestors.back().path;
            if (path.size() > parent.size() && path.compare(0, parent.size(), parent) == 0 &&
                (parent == "/" || path[parent.size()] == '/'))
                return ancestors.back().incomplete;
            ancestors.pop_back();
        }
        return false;
    }
    void add(const std::string &name, bool incomplete) {
        unknown(name);
        ancestors.push_back({name, incomplete});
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
    out << sizes << logicalSize << fields << directField << "\r\n";
    std::string path = pathOf(scan, dir);
    writeRow(out, path, "Folder", scan.sizeOf(dir, Measure::Allocated), scan.sizeOf(dir, Measure::Logical),
             dir.descendants, dir.lastModified, dir.newest, 0, dir.skipped != 0, dir.unread || dir.missed);
    auto row = [&](const std::string &name, const Directory &parent, const Entry &entry) {
        auto *folder = entry.folder.get();
        writeRow(out, name,
                 folder          ? "Folder"
                 : entry.regular ? "File"
                                 : "Other",
                 scan.sizeOf(entry, Measure::Allocated), scan.sizeOf(entry, Measure::Logical),
                 folder ? folder->descendants : 0, entry.modified, entry.accessed, parent.linkCount(entry),
                 folder && folder->skipped, folder && (folder->unread || folder->missed));
    };
    walk(dir, path, progress, row);
    if (!out.flush()) throw std::runtime_error("Couldn’t finish the disk usage report.");
}

UsageReport compareUsage(std::istream &in, const Scan &scan, const Directory &dir, Progress &progress) {
    check(progress);
    UsageReport result;
    result.measure = scan.measure;
    result.root = pathOf(scan, dir);
    result.scanRoot = scan.path;
    result.device = scan.device;
    result.rootInode = scan.root.inode;
    result.after = dir.bytes;
    result.partial = dir.skipped != 0;
    Reader prior(in, result);
    Coverage before, current;
    before.add(result.root, prior.rootUnread);
    current.add(result.root, dir.unread || dir.missed);
    Row old;
    auto next = [&] {
        check(progress);
        if (!prior.next(old)) return false;
        ++progress.entries;
        return true;
    };
    bool more = next();
    auto advance = [&] {
        result.partial |= old.unread;
        if (old.folder()) before.add(old.path, old.directUnread);
        more = next();
    };
    auto remove = [&] {
        if (!old.unread && !current.unknown(old.path))
            record(result, old.folder(), old.path, old.bytes, 0, 0, ChangeKind::Removed);
        advance();
    };
    auto compare = [&](const std::string &name, const Directory &, const Entry &item) {
        while (more && comparePath(old.path, name) < 0) remove();
        RowKind kind = item.folder ? RowKind::Folder : item.regular ? RowKind::File : RowKind::Other;
        bool replaced = more && old.path == name && old.kind != kind;
        bool partialFolder = item.folder && item.folder->skipped;
        result.partial |= partialFolder;
        if (replaced) {
            if (!old.unread) record(result, old.folder(), old.path, old.bytes, 0, 0, ChangeKind::Removed);
            if (item.folder) before.add(name, false);
            if (old.folder()) current.add(name, false);
            advance();
        }
        if (replaced || !more || old.path != name) {
            if (!partialFolder && (replaced || !before.unknown(name)))
                record(result, bool(item.folder), name, 0, item.bytes, item.inode, ChangeKind::Added);
        } else {
            if (old.bytes != item.bytes && !old.unread && !partialFolder)
                record(result, old.folder(), name, old.bytes, item.bytes, item.inode,
                       old.bytes < item.bytes ? ChangeKind::Grew : ChangeKind::Shrank);
            advance();
        }
        if (item.folder) current.add(name, item.folder->unread || item.folder->missed);
    };
    auto path = result.root;
    walk(dir, path, progress, compare);
    while (more) remove();
    for (auto *group : {&result.files, &result.folders})
        std::sort_heap(group->largest.begin(), group->largest.end(), larger);
    return result;
}
}
