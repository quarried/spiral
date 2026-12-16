#include "spiral.hpp"
#include <cstdio>
#include <cstdlib>
#include <ctime>
#include <filesystem>
#include <mutex>
#include <fcntl.h>
#include <unistd.h>
namespace spiral {
std::string logPath() {
    const char *home = getenv("HOME");
    if (!home) return {};
#ifdef __APPLE__
    return std::string(home) + "/Library/Logs/Spiral/activity.log";
#else
    const char *state = getenv("XDG_STATE_HOME");
    return (state && *state ? std::string(state) : std::string(home) + "/.local/state") + "/spiral/activity.log";
#endif
}
void logEvent(bool enabled, const std::string &event, const std::string &detail) {
    if (!enabled) return;
    static std::mutex lock;
    std::lock_guard guard(lock);
    const auto path = logPath();
    if (path.empty()) return;
    std::error_code ec;
    std::filesystem::create_directories(std::filesystem::path(path).parent_path(), ec);
    auto size = std::filesystem::file_size(path, ec);
    if (!ec && size >= 1024 * 1024 && std::rename(path.c_str(), (path + ".1").c_str()) != 0) return;
    int fd = open(path.c_str(), O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) return;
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
