#pragma once
#import "files/paths.hpp"

int stagingSpace(NSURL *location, uint64_t required = 0);

// Keep the original directory open. If its path is reused while a long
// transfer is running, cleanup must never remove the replacement.
class StagingDirectory {
    NSURL *folder = nil;
    int descriptor = -1;

  public:
    StagingDirectory(NSURL *destination, NSError **error, bool beside = false);
    StagingDirectory(const StagingDirectory &) = delete;
    StagingDirectory &operator=(const StagingDirectory &) = delete;
    ~StagingDirectory();
    bool current() const;
    NSURL *url() const { return folder; }
};
