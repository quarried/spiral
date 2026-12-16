#pragma once
#import "network/sftp.hpp"
#include <string>
#include <stdexcept>
#include <vector>

namespace sftp {
// OpenSSH's version 3 wire format (draft-ietf-secsh-filexfer-02).
enum Message : uint8_t {
    Init = 1,
    Version = 2,
    Open = 3,
    Close = 4,
    Read = 5,
    Write = 6,
    LStat = 7,
    FStat = 8,
    OpenDir = 11,
    ReadDir = 12,
    Remove = 13,
    MkDir = 14,
    RmDir = 15,
    RealPath = 16,
    Rename = 18,
    Status = 101,
    ReplyHandle = 102,
    Data = 103,
    Name = 104,
    Attrs = 105
};
struct Failure {
    NSError *error;
};
[[noreturn]] void fail(NSString *text, int code = EIO);

struct Packet {
    std::string bytes;
    size_t index = 0;
    Packet &integer(uint32_t value);
    Packet &offset(uint64_t value);
    Packet &string(std::string_view value);
    Packet &path(NSString *value);
    uint32_t integer();
    uint64_t offset();
    std::string string();
    std::string handle();
    NSString *text();
    void attributes(SPServerItem *entry);
};

struct Reply {
    Message type;
    uint32_t id;
    Packet payload;
    uint32_t status = 0;
    void expect(Message expected) const;
};

struct Channel {
    NSTask *task;
    NSFileHandle *input, *output;
    NSProgress *progress;
    uint32_t sequence = 0;
    bool usable = false;
    Channel() = default;
    Channel(const Channel &) = delete;
    ~Channel() { close(); }
    void open(NSTask *transport);
    void close();
    void check();
    uint32_t send(Message type, const Packet &values);
    Reply receive();
    Reply request(Message type, const Packet &values);
    Packet request(Message type, const Packet &values, Message response);
    void okay(Message type, const Packet &values);

  private:
    void exchange(int fd, char *bytes, size_t count, bool writing);
};
}
