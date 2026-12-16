#import "network/sftp_io.hpp"
#include <arpa/inet.h>
#include <chrono>
#include <fcntl.h>
#include <poll.h>
#include <unistd.h>

namespace sftp {
[[noreturn]] void fail(NSString *text, int code) {
    throw Failure {
        [NSError errorWithDomain:@"SFTP" code:code userInfo:@{NSLocalizedDescriptionKey : text}]
    };
}

static void require(bool ok) {
    if (!ok) fail(@"The server sent an invalid SFTP response.", EPROTO);
}

Packet &Packet::integer(uint32_t n) {
    uint32_t network = htonl(n);
    bytes.append(reinterpret_cast<const char *>(&network), 4);
    return *this;
}
Packet &Packet::offset(uint64_t n) {
    return integer(n >> 32).integer(uint32_t(n));
}
Packet &Packet::string(std::string_view data) {
    require(data.size() <= UINT32_MAX);
    integer(uint32_t(data.size()));
    bytes.append(data);
    return *this;
}
Packet &Packet::path(NSString *value) {
    const char *text = value.UTF8String;
    if (!text || !*text || strlen(text) != [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding])
        fail(@"Choose a valid server path.", EINVAL);
    return string(text);
}
uint32_t Packet::integer() {
    require(bytes.size() - index >= 4);
    uint32_t value;
    memcpy(&value, bytes.data() + index, 4);
    index += 4;
    return ntohl(value);
}
uint64_t Packet::offset() {
    uint64_t high = integer();
    return (high << 32) | integer();
}
std::string Packet::string() {
    uint32_t length = integer();
    require(length <= bytes.size() - index);
    auto result = bytes.substr(index, length);
    index += length;
    return result;
}
std::string Packet::handle() {
    // Version 3 limits opaque file and directory handles to 256 bytes.
    require(bytes.size() - index <= 4 + 256);
    auto value = string();
    require(index == bytes.size());
    return value;
}
NSString *Packet::text() {
    auto raw = string();
    NSString *name = [[NSString alloc] initWithBytes:raw.data() length:raw.size() encoding:NSUTF8StringEncoding];
    if (!name || raw.find('\0') != std::string::npos) fail(@"A server filename can’t be read as UTF-8.", EILSEQ);
    return name;
}
void Packet::attributes(SPServerItem *entry) {
    uint32_t flags = integer();
    require((flags & ~0x8000000fu) == 0);
    if (flags & 1) {
        entry.size = offset();
        entry.hasSize = YES;
    }
    if (flags & 2) {
        entry.owner = integer();
        entry.group = integer();
        entry.hasOwner = YES;
    }
    if (flags & 4) entry.mode = integer();
    if (flags & 8) {
        integer();
        entry.modified = integer();
        entry.hasDate = YES;
    }
    if (flags & 0x80000000u) {
        for (uint32_t n = integer(); n; --n) {
            string();
            string();
        }
    }
}

void Reply::expect(Message expected) const {
    if (type == Status && status) {
        switch (status) {
        case 1:
            fail(@"The server file ended before all data arrived.", EIO);
        case 2:
            fail(@"The server item is no longer available.", ENOENT);
        case 3:
            fail(@"The server denied access to this item.", EACCES);
        case 8:
            fail(@"This server doesn’t support that operation.", ENOTSUP);
        default:
            fail(@"The server couldn’t complete the operation. Check the name, free space and permissions.");
        }
    }
    require(type == expected);
}

void Channel::close() {
    usable = false;
    [input closeAndReturnError:nil];
    [output closeAndReturnError:nil];
    if (task.running) [task terminate];
    task = nil;
    input = output = nil;
    progress = nil;
}
void Channel::check() {
    if (!awaitTransfer(progress)) throw Failure{posixError(ECANCELED)};
}
void Channel::exchange(int fd, char *data, size_t length, bool writing) {
    using Clock = std::chrono::steady_clock;
    auto start = Clock::now();
    int delays = 0;
    while (length) {
        pollfd ready{fd, short(writing ? POLLOUT : POLLIN), 0};
        int status = poll(&ready, 1, 125);
        auto elapsed = Clock::now() - start;
        if ((progress.cancelled && (status == 0 || elapsed >= std::chrono::milliseconds(250))) ||
            (status == 0 && ++delays >= 240) || elapsed >= std::chrono::minutes(2)) {
            usable = false;
            if (progress.cancelled) throw Failure{posixError(ECANCELED)};
            fail(@"The SFTP server stopped responding.", ETIMEDOUT);
        }
        if (status == 0) continue;
        if (status < 0 && errno == EINTR) continue;
        ssize_t count = status < 0 ? -1 : writing ? write(fd, data, length) : read(fd, data, length);
        if (count < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (count <= 0) {
            bool connected = usable;
            usable = false;
            fail(connected ? @"The SFTP connection closed. Reconnect and retry."
                           : @"Couldn’t open SFTP. Check the server address and confirm this Mac already trusts "
                             @"the host and can sign in with SSH without a prompt.",
                 ENOTCONN);
        }
        delays = 0;
        length -= count;
        data += count;
    }
}
void Channel::open(NSTask *transport) {
    check();
    task = transport;
    NSPipe *requests = NSPipe.pipe, *replies = NSPipe.pipe;
    task.standardInput = requests;
    task.standardOutput = replies;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) throw Failure{error ?: posixError(ENOENT)};
    input = requests.fileHandleForWriting;
    output = replies.fileHandleForReading;
    if (fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) < 0 ||
        fcntl(input.fileDescriptor, F_SETFL, O_NONBLOCK) < 0 ||
        fcntl(output.fileDescriptor, F_SETFL, O_NONBLOCK) < 0)
        throw Failure{posixError(errno)};
    send(Init, Packet().integer(3));
    Reply hello = receive();
    if (hello.type != Version || hello.id != 3) fail(@"This server doesn’t offer SFTP version 3.", ENOTSUP);
    usable = true;
}
uint32_t Channel::send(Message type, const Packet &values) {
    Packet frame;
    frame.integer(uint32_t(values.bytes.size()) + (type == Init ? 1 : 5));
    frame.bytes.push_back(char(type));
    if (type != Init) frame.integer(++sequence);
    frame.bytes.append(values.bytes);
    exchange(input.fileDescriptor, frame.bytes.data(), frame.bytes.size(), true);
    return sequence;
}
Reply Channel::receive() {
    uint32_t header;
    exchange(output.fileDescriptor, reinterpret_cast<char *>(&header), 4, false);
    uint32_t length = ntohl(header);
    require(length >= 5 && length <= 2 * 1024 * 1024);
    Packet packet;
    packet.bytes.resize(length);
    exchange(output.fileDescriptor, packet.bytes.data(), length, false);
    Message type = Message(packet.bytes[0]);
    packet.index = 1;
    uint32_t id = packet.integer();
    uint32_t status = type == Status ? packet.integer() : 0;
    return {type, id, std::move(packet), status};
}
Reply Channel::request(Message type, const Packet &values) {
    auto id = send(type, values);
    Reply reply = receive();
    require(id == reply.id);
    return reply;
}
Packet Channel::request(Message type, const Packet &values, Message response) {
    Reply reply = request(type, values);
    reply.expect(response);
    return std::move(reply.payload);
}
void Channel::okay(Message type, const Packet &values) {
    request(type, values, Status);
}
}
