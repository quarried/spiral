#include "spiral.hpp"
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <mutex>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
namespace spiral {
static bool regularLog(const struct stat &file) {
    return S_ISREG(file.st_mode) && file.st_nlink == 1 && file.st_uid == geteuid();
}

std::string logPath() {
    const char *home = getenv("HOME");
    if (!home) return {};
    return std::string(home) + "/Library/Logs/Spiral/activity.log";
}
void logEvent(bool enabled, const std::string &event, const std::string &detail) {
    if (!enabled) return;
    static std::mutex lock;
    std::lock_guard guard(lock);
    const auto path = logPath();
    if (path.empty()) return;
    std::error_code ec;
    auto directory = std::filesystem::path(path).parent_path();
    std::filesystem::create_directories(directory, ec);
    struct stat file{};
    if (ec || lstat(directory.c_str(), &file) || !S_ISDIR(file.st_mode)) return;
    if (lstat(path.c_str(), &file) == 0) {
        if (!regularLog(file)) return;
        if (file.st_size >= 1024 * 1024) {
            const auto previous = path + ".1";
            if (lstat(previous.c_str(), &file) == 0 ? !regularLog(file) : errno != ENOENT) return;
            if (std::rename(path.c_str(), previous.c_str()) != 0) return;
        }
    } else if (errno != ENOENT)
        return;
    int fd = open(path.c_str(), O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (fd < 0) return;
    if (fstat(fd, &file) || !regularLog(file)) {
        close(fd);
        return;
    }
    FILE *f = fdopen(fd, "a");
    if (!f) {
        close(fd);
        return;
    }
    std::time_t now = std::time(nullptr);
    std::tm tm{};
    localtime_r(&now, &tm);
    char date[64];
    std::strftime(date, sizeof date, "%Y-%m-%dT%H:%M:%S%z", &tm);
    std::string line = detail;
    for (char &c : line)
        if (static_cast<unsigned char>(c) < 32) c = ' ';
    std::fprintf(f, "%s  %s  %s\n", date, event.c_str(), line.c_str());
    std::fclose(f);
}
} // namespace spiral
