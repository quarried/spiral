#pragma once
#include "spiral.hpp"
#include <iosfwd>

namespace spiral {
enum class ChangeKind { Added, Removed, Grew, Shrank };
struct SpaceChange {
    std::string path;
    uint64_t before, after, inode;
    ChangeKind kind;
    uint64_t difference() const { return after > before ? after - before : before - after; }
};
struct SpaceChanges {
    uint64_t total = 0;
    std::vector<SpaceChange> largest;
};
struct UsageReport {
    std::string root, scanRoot;
    uint64_t device = 0, rootInode = 0;
    Measure measure = Measure::Allocated;
    uint64_t before = 0, after = 0;
    bool partial = false;
    SpaceChanges files, folders;
};

// Both operations walk in directory order and stream the CSV. Comparing a disk
// with a previous scan never needs to keep a second disk index in memory.
void writeUsage(std::ostream &out, const Scan &scan, const Directory &dir, Progress &progress);
UsageReport compareUsage(std::istream &in, const Scan &scan, const Directory &dir, Progress &progress);
}
