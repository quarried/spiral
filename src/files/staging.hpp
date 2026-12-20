#pragma once
#import "files/paths.hpp"

// Keep the original directory open. If its path is reused while a long
// export is running, cleanup must never remove the replacement.
class StagingDirectory {
    NSURL *folder = nil;
    int descriptor = -1;
    bool keep = false;

  public:
    StagingDirectory(NSURL *destination, NSError **error);
    StagingDirectory(const StagingDirectory &) = delete;
    StagingDirectory &operator=(const StagingDirectory &) = delete;
    ~StagingDirectory();
    bool current() const;
    NSURL *url() const { return folder; }
    int fd() const { return descriptor; }
    void preserve(bool value = true) { keep = value; }
};
