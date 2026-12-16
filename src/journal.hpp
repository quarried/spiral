#pragma once
#include <memory>
#include <string>
#include <vector>

namespace spiral {
class Journal {
    struct Impl;
    std::unique_ptr<Impl> impl;

  public:
    explicit Journal(const std::string &root);
    ~Journal();
    void observe(const std::string &path);
    bool drain(std::vector<std::string> &paths);
};
}
