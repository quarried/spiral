#import "files/contents.hpp"
#include <CommonCrypto/CommonDigest.h>
#include <algorithm>
#include <array>
#include <cstring>
#include <fcntl.h>
#include <sys/xattr.h>
#include <unistd.h>
#include <vector>

namespace {
constexpr size_t chunk = 256 * 1024;
struct ReadHandle {
    int fd;
    explicit ReadHandle(NSURL *url)
        : fd(open(url.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)) {}
    ReadHandle(const ReadHandle &) = delete;
    ReadHandle &operator=(const ReadHandle &) = delete;
    ~ReadHandle() {
        if (fd >= 0) close(fd);
    }
};

bool readChunk(int fd, uint8_t *buffer, size_t size, NSError **error) {
    while (size) {
        ssize_t count = read(fd, buffer, size);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) {
            if (error) *error = posixError(count == 0 ? EIO : errno);
            return false;
        }
        buffer += count;
        size -= count;
    }
    return true;
}
ssize_t forkSize(int fd) {
    ssize_t size = fgetxattr(fd, XATTR_RESOURCEFORK_NAME, nullptr, 0, 0, 0);
    return size < 0 && (errno == ENOATTR || errno == ENOTSUP) ? 0 : size;
}

bool equalForks(int left, int right, uint8_t *buffer, SPCancelled cancelled) {
    ssize_t size = forkSize(left);
    if (size < 0 || size > UINT32_MAX || size != forkSize(right)) return false;
    for (ssize_t offset = 0; offset < size;) {
        if (cancelled && cancelled()) return false;
        ssize_t count = std::min<ssize_t>(chunk, size - offset);
        auto readFork = [&](int fd, uint8_t *out) {
            return fgetxattr(fd, XATTR_RESOURCEFORK_NAME, out, count, uint32_t(offset), 0);
        };
        if (readFork(left, buffer) != count || readFork(right, buffer + chunk) != count ||
            memcmp(buffer, buffer + chunk, count))
            return false;
        offset += count;
    }
    return true;
}
}

BOOL equalContents(NSURL *left, NSURL *right, SPCancelled cancelled, NSError **error, BOOL syncTarget) {
    ReadHandle one(left);
    if (one.fd < 0) {
        if (error) *error = posixError(errno);
        return NO;
    }
    ReadHandle two(right);
    if (two.fd < 0) {
        if (error) *error = posixError(errno);
        return NO;
    }
    struct stat a{}, b{};
    if (fstat(one.fd, &a) || fstat(two.fd, &b)) {
        if (error) *error = posixError(errno);
        return NO;
    }
    if (!S_ISREG(a.st_mode) || !S_ISREG(b.st_mode) || a.st_size != b.st_size) return NO;
    // Keep the comparison buffer per worker so a folder of small files doesn't
    // allocate and clear half a megabyte for each item.
    thread_local std::vector<uint8_t> bytes(chunk * 2);
    for (off_t offset = 0; offset < a.st_size;) {
        if (cancelled && cancelled()) {
            if (error) *error = posixError(ECANCELED);
            return NO;
        }
        size_t count = std::min<off_t>(chunk, a.st_size - offset);
        if (!readChunk(one.fd, bytes.data(), count, error) ||
            !readChunk(two.fd, bytes.data() + chunk, count, error) ||
            memcmp(bytes.data(), bytes.data() + chunk, count))
            return NO;
        offset += count;
    }
    if (!equalForks(one.fd, two.fd, bytes.data(), cancelled)) return NO;
    if (syncTarget && fsync(two.fd)) {
        if (error) *error = posixError(errno);
        return NO;
    }
    struct stat endA{}, endB{};
    return !lstat(left.fileSystemRepresentation, &endA) && !lstat(right.fileSystemRepresentation, &endB) &&
           sameVersion(a, endA) && sameVersion(b, endB);
}

BOOL hasResourceFork(NSURL *url) {
    ssize_t size = getxattr(url.fileSystemRepresentation, XATTR_RESOURCEFORK_NAME, nullptr, 0, 0, XATTR_NOFOLLOW);
    if (size >= 0) return size > 0;
    // An unreadable fork must never make a file eligible for automatic matching.
    return errno != ENOATTR && errno != ENOTSUP;
}

NSString *sha256(NSURL *url, SPCancelled cancelled, NSError **error) {
    ReadHandle file(url);
    struct stat before{}, after{};
    if (file.fd < 0 || fstat(file.fd, &before)) {
        if (error) *error = posixError(errno);
        return nil;
    }
    if (!S_ISREG(before.st_mode) || (before.st_flags & SF_DATALESS)) {
        if (error) *error = posixError(ENOTSUP);
        return nil;
    }
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    std::vector<uint8_t> buffer(std::min<off_t>(chunk, before.st_size));
    for (off_t remaining = before.st_size; remaining > 0;) {
        if (cancelled && cancelled()) {
            if (error) *error = posixError(ECANCELED);
            return nil;
        }
        size_t length = std::min<off_t>(chunk, remaining);
        if (!readChunk(file.fd, buffer.data(), length, error)) return nil;
        CC_SHA256_Update(&context, buffer.data(), CC_LONG(length));
        remaining -= length;
    }
    if (lstat(url.fileSystemRepresentation, &after) || !sameVersion(before, after)) {
        if (error) *error = posixError(ESTALE);
        return nil;
    }
    std::array<uint8_t, CC_SHA256_DIGEST_LENGTH> digest;
    CC_SHA256_Final(digest.data(), &context);
    constexpr char alphabet[] = "0123456789abcdef";
    char text[CC_SHA256_DIGEST_LENGTH * 2];
    for (size_t i = 0; i < digest.size(); ++i) {
        text[2 * i] = alphabet[digest[i] >> 4];
        text[2 * i + 1] = alphabet[digest[i] & 15];
    }
    return [[NSString alloc] initWithBytes:text length:sizeof(text) encoding:NSASCIIStringEncoding];
}
