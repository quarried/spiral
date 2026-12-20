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

}

BOOL equalContents(NSURL *left, NSURL *right, SPCancelled cancelled, NSURL **unread) {
    auto failed = [&](NSURL *url) {
        if (unread) *unread = url;
        return NO;
    };
    ReadHandle one(left);
    if (one.fd < 0) return failed(left);
    ReadHandle two(right);
    if (two.fd < 0) return failed(right);
    struct stat a{}, b{};
    auto regular = [](int fd, struct stat &st) {
        return !fstat(fd, &st) && S_ISREG(st.st_mode) && !(st.st_flags & SF_DATALESS) && st.st_size >= 0;
    };
    if (!regular(one.fd, a)) return failed(left);
    if (!regular(two.fd, b)) return failed(right);
    if (a.st_size != b.st_size) return NO;
    // Duplicate review excludes resource forks. Check the opened files as well.
    if (forkSize(one.fd) != 0) return failed(left);
    if (forkSize(two.fd) != 0) return failed(right);
    // Keep the comparison buffer per worker so a folder of small files doesn't
    // allocate and clear half a megabyte for each item.
    thread_local std::vector<uint8_t> bytes(chunk * 2);
    BOOL equal = YES;
    for (off_t offset = 0; offset < a.st_size;) {
        if (cancelled && cancelled()) return NO;
        size_t count = std::min<off_t>(chunk, a.st_size - offset);
        if (!readChunk(one.fd, bytes.data(), count, nullptr)) return failed(left);
        if (!readChunk(two.fd, bytes.data() + chunk, count, nullptr)) return failed(right);
        if (memcmp(bytes.data(), bytes.data() + chunk, count)) {
            equal = NO;
            break;
        }
        offset += count;
    }
    struct stat endA{}, endB{};
    if (lstat(left.fileSystemRepresentation, &endA) || !sameVersion(a, endA)) return failed(left);
    if (lstat(right.fileSystemRepresentation, &endB) || !sameVersion(b, endB)) return failed(right);
    return equal;
}

BOOL hasResourceFork(NSURL *url, BOOL *unread) {
    ssize_t size = getxattr(url.fileSystemRepresentation, XATTR_RESOURCEFORK_NAME, nullptr, 0, 0, XATTR_NOFOLLOW);
    BOOL unknown = size < 0 && errno != ENOATTR && errno != ENOTSUP;
    if (unread) *unread = unknown;
    if (size >= 0) return size > 0;
    // An unreadable fork must never make a file eligible for automatic matching.
    return unknown;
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
    thread_local std::vector<uint8_t> buffer(chunk);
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
