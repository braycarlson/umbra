const std = @import("std");

const sys = @import("../sys.zig");
const wire = @import("wire.zig");

const assert = std.debug.assert;

const linux = std.os.linux;

const Client = @This();

message_storage: [receive_bytes_max]u8,
pending_count: u8,
pending_lengths: [pending_count_max]u32,
pending_offsets: [pending_count_max]u32,
pending_read: u8,
pending_storage: [pending_bytes_max]u8,
pending_used: u32,
receive_buffer: [receive_bytes_max]u8,
receive_length: u32,
send_buffer: [send_bytes_max]u8,
serial_next: u32,
socket_fd: ?sys.Fd,
unique_name: [name_bytes_max]u8,
unique_name_len: u32,

pub const address_bytes_max: u32 = 256;
pub const name_bytes_max: u32 = 128;
pub const header_bytes_max: u32 = 1024;
pub const send_bytes_max: u32 = 272 * 1024;
pub const receive_bytes_max: u32 = 320 * 1024;
pub const auth_bytes_max: u32 = 512;
pub const read_attempts_max: u32 = 4096;
pub const address_entries_max: u32 = 32;
pub const error_bytes_max: u32 = 256;
pub const reply_scan_max: u32 = 64;
pub const reply_timeout_ms: i32 = 5_000;
pub const pending_bytes_max: u32 = 64 * 1024;
pub const pending_count_max: u8 = 16;
pub const error_failed = "org.freedesktop.DBus.Error.Failed";
pub const error_invalid_args = "org.freedesktop.DBus.Error.InvalidArgs";
pub const error_unknown_interface = "org.freedesktop.DBus.Error.UnknownInterface";
pub const error_unknown_method = "org.freedesktop.DBus.Error.UnknownMethod";
pub const error_unknown_object = "org.freedesktop.DBus.Error.UnknownObject";

pub const Error = error{
    AddressMissing,
    AddressUnsupported,
    AuthFailed,
    ConnectFailed,
    HelloFailed,
    Incomplete,
    NotConnected,
    ReceiveFailed,
    ReplyTimeout,
    SendFailed,
    TooLarge,
};

pub const FrameError = error{ Incomplete, ReceiveFailed };

pub const Message = struct {
    body: []const u8,
    header: wire.Header,
};

pub const SendError = error{ NotConnected, SendFailed, TooLarge };

comptime {
    assert(address_bytes_max > 0);
    assert(header_bytes_max >= 256);
    assert(send_bytes_max > header_bytes_max);
    assert(send_bytes_max < receive_bytes_max);
    assert(auth_bytes_max > 64);
    assert(read_attempts_max > 0);
    assert(address_entries_max > 0);
    assert(error_bytes_max > 64);
    assert(reply_scan_max > 0);
    assert(reply_timeout_ms > 0);
    assert(pending_bytes_max <= receive_bytes_max);
    assert(pending_count_max > 0);
    assert(error_failed.len > 0);
    assert(error_invalid_args.len > 0);
    assert(error_unknown_interface.len > 0);
    assert(error_unknown_method.len > 0);
}

pub fn init(client: *Client) void {
    client.receive_length = 0;
    client.serial_next = 1;
    client.socket_fd = null;
    client.unique_name_len = 0;

    client.clear_pending();

    assert(!client.is_connected());
    assert(!client.has_pending());
}

pub fn connect(client: *Client) Error!void {
    if (client.socket_fd != null) {
        return;
    }

    var sockaddr = linux.sockaddr.un{ .family = linux.AF.UNIX, .path = undefined };

    const length = try session_address(&sockaddr);

    const fd = sys.unix_socket() catch {
        return Error.ConnectFailed;
    };

    errdefer sys.close(fd);

    sys.connect(fd, &sockaddr, length) catch {
        return Error.ConnectFailed;
    };

    try authenticate(fd);

    client.socket_fd = fd;
    client.serial_next = 1;
    client.receive_length = 0;
    client.unique_name_len = 0;

    client.clear_pending();

    client.hello() catch {
        client.socket_fd = null;

        return Error.HelloFailed;
    };

    assert(client.socket_fd != null);
}

fn session_address(sockaddr: *linux.sockaddr.un) Error!u32 {
    var environ: sys.Environ = undefined;

    environ.load();

    const address = environ.get("DBUS_SESSION_BUS_ADDRESS") orelse
        return Error.AddressMissing;

    const path = parse_unix_path(address) orelse return Error.AddressUnsupported;
    if (path.value.len == 0) return Error.AddressUnsupported;
    if (path.value.len >= address_bytes_max) return Error.AddressUnsupported;

    @memset(&sockaddr.path, 0);

    var offset: u32 = 0;

    if (path.abstract) {
        sockaddr.path[0] = 0;
        offset = 1;
    }

    if (offset + path.value.len >= sockaddr.path.len) {
        return Error.AddressUnsupported;
    }

    var index: u32 = 0;

    while (index < path.value.len) : (index += 1) {
        assert(offset + index < sockaddr.path.len);

        sockaddr.path[offset + index] = path.value[index];
    }

    const length: u32 = @intCast(@offsetOf(linux.sockaddr.un, "path") +
        offset + path.value.len + @intFromBool(!path.abstract));

    assert(length <= @sizeOf(linux.sockaddr.un));

    return length;
}

pub fn disconnect(client: *Client) void {
    const fd = client.socket_fd orelse return;

    sys.close(fd);

    client.socket_fd = null;
    client.receive_length = 0;
    client.unique_name_len = 0;

    client.clear_pending();

    assert(client.socket_fd == null);
}

pub fn is_connected(client: *const Client) bool {
    return client.socket_fd != null;
}

pub fn descriptor(client: *const Client) ?sys.Fd {
    return client.socket_fd;
}

pub fn name(client: *const Client) []const u8 {
    assert(client.unique_name_len <= name_bytes_max);

    return client.unique_name[0..client.unique_name_len];
}

pub fn next_serial(client: *Client) u32 {
    const result = client.serial_next;

    client.serial_next +%= 1;

    if (client.serial_next == 0) {
        client.serial_next = 1;
    }

    assert(result > 0);

    return result;
}

pub fn send(client: *Client, options: wire.MessageOptions, body: []const u8) SendError!u32 {
    assert(options.kind != .invalid);
    assert(options.serial > 0);

    const fd = client.socket_fd orelse return SendError.NotConnected;

    if (body.len > send_bytes_max - header_bytes_max) {
        return SendError.TooLarge;
    }

    var writer = wire.Writer.init(&client.send_buffer);

    wire.write_header(&writer, options, @intCast(body.len)) catch {
        return SendError.TooLarge;
    };

    writer.put_slice(body) catch {
        return SendError.TooLarge;
    };

    sys.write_all(fd, writer.bytes()) catch {
        return SendError.SendFailed;
    };

    return options.serial;
}

pub fn send_best_effort(client: *Client, options: wire.MessageOptions, body: []const u8) void {
    assert(options.kind != .method_call);
    assert(body.len <= send_bytes_max - header_bytes_max);

    _ = client.send(options, body) catch |err| switch (err) {
        error.NotConnected, error.SendFailed, error.TooLarge => return,
    };
}

pub const Frame = struct {
    body_start: u32,
    header: wire.Header,
    total: u32,
};

pub fn parse_frame(buffer: []const u8) FrameError!Frame {
    assert(buffer.len <= receive_bytes_max);

    const length = wire.peek_length(buffer) catch |err| switch (err) {
        error.Truncated => return FrameError.Incomplete,
        error.Malformed, error.Overflow, error.UnsupportedEndian => return FrameError.ReceiveFailed,
    };

    if (length > buffer.len) {
        return FrameError.Incomplete;
    }

    const header = wire.parse(buffer[0..length]) catch {
        return FrameError.ReceiveFailed;
    };

    if (header.body_length >= length) {
        return FrameError.ReceiveFailed;
    }

    const result = Frame{
        .body_start = length - header.body_length,
        .header = header,
        .total = length,
    };

    assert(result.body_start <= result.total);
    assert(result.total >= wire.header_bytes_min);

    return result;
}

pub fn take_message(client: *Client) Error!Message {
    if (client.socket_fd == null) {
        return Error.NotConnected;
    }

    if (client.has_pending()) {
        return try client.take_pending();
    }

    const frame = try parse_frame(client.receive_buffer[0..client.receive_length]);

    assert(frame.total <= client.receive_length);

    @memcpy(client.message_storage[0..frame.total], client.receive_buffer[0..frame.total]);

    client.consume(frame.total);

    const stored = client.message_storage[0..frame.total];

    const header = wire.parse(stored) catch {
        return Error.ReceiveFailed;
    };

    const message = Message{ .body = stored[frame.body_start..frame.total], .header = header };

    return message;
}

pub fn has_pending(client: *const Client) bool {
    return client.pending_read < client.pending_count;
}

fn take_pending(client: *Client) Error!Message {
    assert(client.pending_read < client.pending_count);

    const offset = client.pending_offsets[client.pending_read];
    const length = client.pending_lengths[client.pending_read];

    client.pending_read += 1;

    if (client.pending_read == client.pending_count) {
        client.clear_pending();
    }

    assert(length <= receive_bytes_max);

    @memcpy(client.message_storage[0..length], client.pending_storage[offset .. offset + length]);

    const stored = client.message_storage[0..length];

    const header = wire.parse(stored) catch {
        return Error.ReceiveFailed;
    };

    assert(header.body_length < length);

    const message = Message{
        .body = stored[length - header.body_length .. length],
        .header = header,
    };

    return message;
}

fn stash_frame(client: *Client, frame_bytes: []const u8) void {
    assert(frame_bytes.len > 0);

    if (client.pending_count == pending_count_max) {
        return;
    }

    if (frame_bytes.len > pending_bytes_max - client.pending_used) {
        return;
    }

    const offset = client.pending_used;

    @memcpy(client.pending_storage[offset .. offset + frame_bytes.len], frame_bytes);

    client.pending_offsets[client.pending_count] = offset;
    client.pending_lengths[client.pending_count] = @intCast(frame_bytes.len);
    client.pending_used += @intCast(frame_bytes.len);
    client.pending_count += 1;

    assert(client.pending_count <= pending_count_max);
    assert(client.pending_used <= pending_bytes_max);
}

fn clear_pending(client: *Client) void {
    client.pending_count = 0;
    client.pending_read = 0;
    client.pending_used = 0;

    assert(client.pending_read == client.pending_count);
    assert(client.pending_used == 0);
}

pub fn fill(client: *Client, blocking: bool) Error!bool {
    const fd = client.socket_fd orelse return Error.NotConnected;

    if (client.receive_length >= receive_bytes_max) {
        return Error.ReceiveFailed;
    }

    const count = sys.read(fd, client.receive_buffer[client.receive_length..]) catch |err| {
        if (blocking) {
            return Error.ReceiveFailed;
        }

        if (err == sys.Error.WouldBlock) {
            return false;
        }

        return Error.ReceiveFailed;
    };

    if (count == 0) {
        return Error.ReceiveFailed;
    }

    client.receive_length += @intCast(count);

    assert(client.receive_length <= receive_bytes_max);

    return true;
}

pub fn wait_for_reply(client: *Client, serial: u32) Error!Message {
    assert(serial > 0);

    const fd = client.socket_fd orelse return Error.NotConnected;

    var attempts: u32 = 0;

    while (attempts < read_attempts_max) : (attempts += 1) {
        var scanned: u32 = 0;

        while (scanned < reply_scan_max) : (scanned += 1) {
            const received = client.receive_buffer[0..client.receive_length];

            const frame = parse_frame(received) catch |err| switch (err) {
                error.Incomplete => break,
                else => |failure| return failure,
            };

            assert(frame.total <= client.receive_length);

            if (frame.header.reply_serial == serial) {
                @memcpy(client.message_storage[0..frame.total], received[0..frame.total]);

                client.consume(frame.total);

                const stored = client.message_storage[0..frame.total];

                const header = wire.parse(stored) catch {
                    return Error.ReceiveFailed;
                };

                const message = Message{
                    .body = stored[frame.body_start..frame.total],
                    .header = header,
                };

                return message;
            }

            client.stash_frame(client.receive_buffer[0..frame.total]);
            client.consume(frame.total);
        }

        const ready = sys.poll_in(fd, reply_timeout_ms) catch {
            return Error.ReceiveFailed;
        };

        if (!ready) {
            return Error.ReplyTimeout;
        }

        _ = try client.fill(true);
    }

    return Error.ReplyTimeout;
}

pub fn reply_error(
    client: *Client,
    serial: u32,
    sender: []const u8,
    failure: []const u8,
    text: []const u8,
) void {
    assert(serial != 0);
    assert(sender.len <= wire.string_bytes_max);
    assert(failure.len > 0);
    assert(text.len <= wire.string_bytes_max);

    if (client.socket_fd == null) {
        return;
    }

    var storage: [error_bytes_max]u8 = undefined;
    var writer = wire.Writer.init(&storage);

    writer.put_string(text) catch |err| switch (err) {
        error.Malformed, error.Overflow, error.Truncated, error.UnsupportedEndian => return,
    };

    client.send_best_effort(.{
        .destination = sender,
        .error_name = failure,
        .kind = .error_reply,
        .reply_serial = serial,
        .serial = client.next_serial(),
        .signature = "s",
    }, writer.bytes());
}

fn consume(client: *Client, length: u32) void {
    assert(length <= client.receive_length);

    const rest = client.receive_length - length;

    var index: u32 = 0;

    while (index < rest) : (index += 1) {
        assert(length + index < receive_bytes_max);

        client.receive_buffer[index] = client.receive_buffer[length + index];
    }

    client.receive_length = rest;

    assert(client.receive_length <= receive_bytes_max);
}

fn hello(client: *Client) Error!void {
    const serial = client.next_serial();

    _ = try client.send(.{
        .destination = "org.freedesktop.DBus",
        .interface = "org.freedesktop.DBus",
        .kind = .method_call,
        .member = "Hello",
        .path = "/org/freedesktop/DBus",
        .serial = serial,
    }, &.{});

    const reply = try client.wait_for_reply(serial);

    if (reply.header.kind != .method_return) {
        return Error.HelloFailed;
    }

    var reader = wire.Reader.init(reply.body);

    const assigned = reader.take_string() catch {
        return Error.HelloFailed;
    };

    if (assigned.len == 0) return Error.HelloFailed;
    if (assigned.len >= name_bytes_max) return Error.HelloFailed;

    var index: u32 = 0;

    while (index < assigned.len) : (index += 1) {
        assert(index < name_bytes_max);

        client.unique_name[index] = assigned[index];
    }

    client.unique_name_len = @intCast(assigned.len);

    assert(client.unique_name_len > 0);
}

fn authenticate(fd: sys.Fd) Error!void {
    assert(fd >= 0);

    var request: [auth_bytes_max]u8 = undefined;

    const uid = linux.getuid();

    var digits: [16]u8 = undefined;

    const decimal = std.mem.print(&digits, "{d}", .{uid}) catch {
        return Error.AuthFailed;
    };

    var hex: [32]u8 = undefined;

    if (decimal.len * 2 > hex.len) {
        return Error.AuthFailed;
    }

    var index: u32 = 0;

    while (index < decimal.len) : (index += 1) {
        assert(index * 2 + 1 < hex.len);

        hex[index * 2] = to_hex(decimal[index] >> 4);
        hex[index * 2 + 1] = to_hex(decimal[index] & 0x0F);
    }

    const line = std.mem.print(
        &request,
        "\x00AUTH EXTERNAL {s}\r\n",
        .{hex[0 .. decimal.len * 2]},
    ) catch {
        return Error.AuthFailed;
    };

    sys.write_all(fd, line) catch {
        return Error.AuthFailed;
    };

    var response: [auth_bytes_max]u8 = undefined;
    const reply = try read_line(fd, &response);

    if (!std.mem.startsWith(u8, reply, "OK")) {
        return Error.AuthFailed;
    }

    sys.write_all(fd, "BEGIN\r\n") catch {
        return Error.AuthFailed;
    };
}

fn read_line(fd: sys.Fd, buffer: []u8) Error![]const u8 {
    assert(fd >= 0);
    assert(buffer.len > 0);

    var length: u32 = 0;
    var attempts: u32 = 0;

    while (attempts < read_attempts_max) : (attempts += 1) {
        if (length >= buffer.len) {
            return Error.AuthFailed;
        }

        const count = sys.read(fd, buffer[length .. length + 1]) catch {
            return Error.AuthFailed;
        };

        if (count == 0) {
            return Error.AuthFailed;
        }

        length += 1;

        if (std.mem.endsWith(u8, buffer[0..length], "\r\n")) {
            return buffer[0 .. length - 2];
        }
    }

    return Error.AuthFailed;
}

fn to_hex(value: u8) u8 {
    assert(value < 16);

    const result: u8 = if (value < 10) '0' + value else 'a' + (value - 10);
    assert(std.ascii.isHex(result));

    return result;
}

const UnixPath = struct {
    abstract: bool,
    value: []const u8,
};

pub fn parse_unix_path(address: []const u8) ?UnixPath {
    assert(address.len <= sys.environ_bytes_max);

    var entries = std.mem.splitScalar(u8, address, ';');
    var visited: u32 = 0;

    while (visited < address_entries_max) : (visited += 1) {
        const entry = entries.next() orelse return null;

        if (!std.mem.startsWith(u8, entry, "unix:")) {
            continue;
        }

        var options = std.mem.splitScalar(u8, entry["unix:".len..], ',');
        var scanned: u32 = 0;

        while (scanned < address_entries_max) : (scanned += 1) {
            const option = options.next() orelse break;

            if (std.mem.startsWith(u8, option, "path=")) {
                return .{ .abstract = false, .value = option["path=".len..] };
            }

            if (std.mem.startsWith(u8, option, "abstract=")) {
                return .{ .abstract = true, .value = option["abstract=".len..] };
            }
        }

        if (options.peek() != null) {
            return null;
        }
    }

    return null;
}

const testing = std.testing;

test "parse_unix_path reads a filesystem socket" {
    const parsed = parse_unix_path("unix:path=/run/user/1000/bus");

    try testing.expect(parsed != null);
    try testing.expect(!parsed.?.abstract);
    try testing.expectEqualStrings("/run/user/1000/bus", parsed.?.value);
}

test "parse_unix_path reads an abstract socket" {
    const parsed = parse_unix_path("unix:abstract=/tmp/dbus-abc,guid=deadbeef");

    try testing.expect(parsed != null);
    try testing.expect(parsed.?.abstract);
    try testing.expectEqualStrings("/tmp/dbus-abc", parsed.?.value);
}

test "parse_unix_path skips a non unix transport" {
    try testing.expect(parse_unix_path("tcp:host=localhost,port=1234") == null);
}

test "parse_unix_path scans every semicolon separated entry" {
    const parsed = parse_unix_path("tcp:host=x;unix:path=/run/bus");

    try testing.expect(parsed != null);
    try testing.expectEqualStrings("/run/bus", parsed.?.value);
}

test "to_hex covers the whole nibble range" {
    try testing.expectEqual(@as(u8, '0'), to_hex(0));
    try testing.expectEqual(@as(u8, '9'), to_hex(9));
    try testing.expectEqual(@as(u8, 'a'), to_hex(10));
    try testing.expectEqual(@as(u8, 'f'), to_hex(15));
}

test "next_serial never hands out zero" {
    const client = try testing.allocator.create(Client);
    defer testing.allocator.destroy(client);

    client.init();

    client.serial_next = 0xFFFFFFFF;

    _ = client.next_serial();

    try testing.expectEqual(@as(u32, 1), client.serial_next);
}

test "send without a connection is rejected" {
    const client = try testing.allocator.create(Client);
    defer testing.allocator.destroy(client);

    client.init();

    const sent = client.send(.{ .kind = .signal, .serial = 1 }, &.{});

    try testing.expectError(Error.NotConnected, sent);
}

test "a best effort message is dropped without a connection and arrives over one" {
    const client = try testing.allocator.create(Client);
    defer testing.allocator.destroy(client);

    client.init();

    const options: wire.MessageOptions = .{
        .interface = "org.example.Item",
        .kind = .signal,
        .member = "Changed",
        .path = "/item",
        .serial = 7,
        .signature = "s",
    };

    var storage: [64]u8 = undefined;
    var writer = wire.Writer.init(&storage);

    try writer.put_string("value");

    client.send_best_effort(options, writer.bytes());

    var sockets: [2]sys.Fd = undefined;

    const raw = linux.socketpair(linux.AF.UNIX, linux.SOCK.STREAM, 0, &sockets);

    try testing.expect(sys.ok(raw));
    defer sys.close(sockets[1]);

    client.socket_fd = sockets[0];
    defer client.disconnect();

    client.send_best_effort(options, writer.bytes());

    var received: [512]u8 = undefined;

    const length = try sys.read(sockets[1], &received);
    const frame = try parse_frame(received[0..length]);

    try testing.expectEqual(length, frame.total);
    try testing.expectEqual(options.serial, frame.header.serial);
    try testing.expectEqualStrings(options.member, frame.header.member);
    try testing.expectEqualStrings(writer.bytes(), received[frame.body_start..frame.total]);
}

fn stage_frame(
    client: *Client,
    offset: u32,
    member: []const u8,
    path: []const u8,
    serial: u32,
) !u32 {
    assert(offset < receive_bytes_max);
    assert(member.len > 0);
    assert(path.len > 0);
    assert(path[0] == '/');
    assert(serial > 0);

    var storage: [512]u8 = undefined;
    var writer = wire.Writer.init(&storage);

    try wire.write_header(&writer, .{
        .kind = .method_call,
        .member = member,
        .path = path,
        .serial = serial,
    }, 0);

    const length = writer.length;

    @memcpy(client.receive_buffer[offset .. offset + length], storage[0..length]);

    return length;
}

test "two coalesced messages survive their own dispatch" {
    const client = try testing.allocator.create(Client);
    defer testing.allocator.destroy(client);

    client.init();

    client.socket_fd = -1;
    defer client.socket_fd = null;

    const first = try stage_frame(client, 0, "First", "/one", 1);
    const second = try stage_frame(client, first, "Second", "/two", 2);

    client.receive_length = first + second;

    const one = try client.take_message();

    try testing.expectEqualStrings("First", one.header.member);
    try testing.expectEqualStrings("/one", one.header.path);
    try testing.expectEqual(@as(u32, second), client.receive_length);

    const two = try client.take_message();

    try testing.expectEqualStrings("Second", two.header.member);
    try testing.expectEqualStrings("/two", two.header.path);
    try testing.expectEqual(@as(u32, 0), client.receive_length);
    try testing.expectError(error.Incomplete, client.take_message());
}
