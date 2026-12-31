const std = @import("std");

const Client = @import("dbus.zig").Client;
const interface = @import("../interface.zig");
const portal = @import("portal.zig");
const sys = @import("sys.zig");
const wire = @import("dbus.zig").wire;

const assert = std.debug.assert;

const linux = std.os.linux;

const FileChooser = @This();

body: [portal.body_bytes_max]u8,
cancel_requested: std.atomic.Value(bool),
client: Client,
running: std.atomic.Value(bool),
wake: sys.Fd,

pub const CapacityError = portal.CapacityError;
pub const Error = CapacityError || PlatformError || RequestError;
pub const Filter = portal.Filter;

pub const Outcome = union(enum) {
    cancelled,
    chosen: []const u8,
};

pub const PlatformError = error{
    ChooserFailed,
    UriUnsupported,
};

pub const Request = portal.Request;
pub const RequestError = portal.RequestError;

const Call = struct {
    handle: [portal.handle_bytes_max]u8,
    handle_length: u32,
    owner: [Client.name_bytes_max]u8,
    owner_length: u32,
    serial: u32,

    fn init(call: *Call, unique_name: []const u8) PlatformError!void {
        assert(unique_name.len <= Client.name_bytes_max);

        const handle = portal.request_path(&call.handle, unique_name) orelse {
            return error.ChooserFailed;
        };

        call.handle_length = @intCast(handle.len);
        call.owner_length = 0;
        call.serial = 0;

        assert(call.handle_length > 0);
        assert(portal.is_handle(call.handle_slice()));
    }

    fn handle_slice(call: *const Call) []const u8 {
        assert(call.handle_length > 0);
        assert(call.handle_length <= portal.handle_bytes_max);

        return call.handle[0..call.handle_length];
    }

    fn handle_set(call: *Call, handle: []const u8) void {
        assert(portal.is_handle(handle));
        assert(handle.len <= portal.handle_bytes_max);

        @memcpy(call.handle[0..handle.len], handle);

        call.handle_length = @intCast(handle.len);
    }

    fn owner_slice(call: *const Call) []const u8 {
        assert(call.owner_length <= Client.name_bytes_max);

        return call.owner[0..call.owner_length];
    }

    fn owner_set(call: *Call, owner: []const u8) PlatformError!void {
        assert(owner.len <= wire.string_bytes_max);

        if (call.owner_length > 0) return error.ChooserFailed;
        if (owner.len == 0) return error.ChooserFailed;
        if (owner.len > Client.name_bytes_max) return error.ChooserFailed;

        @memcpy(call.owner[0..owner.len], owner);

        call.owner_length = @intCast(owner.len);

        assert(call.owner_length > 0);
    }

    fn respond(call: *const Call, message: *const Client.Message, buffer: []u8) Error!Step {
        assert(message.header.kind == .signal);
        assert(buffer.len > 0);

        if (call.owner_length == 0) return .pending;

        const owner = call.owner_slice();

        if (portal.is_owner_lost(message, owner)) return error.ChooserFailed;
        if (!call.is_response(&message.header)) return .pending;

        const response = portal.parse_response(message) catch return error.ChooserFailed;

        switch (response) {
            .cancelled => return .{ .finished = .cancelled },
            .chosen => |uri| return .{ .finished = .{ .chosen = try decode(uri, buffer) } },
            .failed => return error.ChooserFailed,
        }
    }

    fn is_response(call: *const Call, header: *const wire.Header) bool {
        assert(call.owner_length > 0);
        assert(header.kind == .signal);

        if (!std.mem.eql(u8, header.sender, call.owner_slice())) return false;
        if (!std.mem.eql(u8, header.path, call.handle_slice())) return false;
        if (!std.mem.eql(u8, header.interface, portal.request_interface)) return false;
        return std.mem.eql(u8, header.member, portal.response_member);
    }
};

const Step = union(enum) {
    finished: Outcome,
    pending,
};

const Wake = enum {
    cancelled,
    pending,
};

pub const filter_count_max = portal.filter_count_max;
pub const filter_name_bytes_max = portal.filter_name_bytes_max;
pub const mime_type_bytes_max = portal.mime_type_bytes_max;
pub const mime_type_count_max = portal.mime_type_count_max;
pub const parent_bytes_max = portal.parent_bytes_max;
pub const supported = true;
pub const title_bytes_max = portal.title_bytes_max;
const wait_rounds_max: u32 = 1 << 20;
const wake_bytes: u32 = @sizeOf(u64);

comptime {
    assert(supported);
    assert(wait_rounds_max > Client.read_attempts_max);
    assert(wake_bytes == 8);
}

pub fn init(chooser: *FileChooser) PlatformError!void {
    const raw = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
    if (!sys.ok(raw)) return error.ChooserFailed;

    chooser.cancel_requested = .init(false);
    chooser.running = .init(false);
    chooser.wake = @intCast(raw);

    chooser.client.init();

    assert(chooser.wake >= 0);
    assert(!chooser.client.is_connected());
}

pub fn deinit(chooser: *FileChooser) void {
    assert(!chooser.running.load(.seq_cst));
    assert(!chooser.client.is_connected());

    sys.close(chooser.wake);

    chooser.wake = -1;
}

pub fn open_file(chooser: *FileChooser, request: *const Request, buffer: []u8) Error!Outcome {
    assert(buffer.len > 0);
    assert(chooser.wake >= 0);

    try request.validate();

    const busy = chooser.running.swap(true, .seq_cst);
    defer chooser.running.store(false, .seq_cst);

    assert(!busy);

    chooser.wake_drain();

    if (chooser.cancel_take()) return .cancelled;

    chooser.client.connect() catch return error.ChooserFailed;
    defer chooser.client.disconnect();

    var call: Call = undefined;

    try call.init(chooser.client.name());
    try chooser.subscribe(&call);

    if (chooser.cancel_take()) return .cancelled;

    call.serial = try chooser.send_open_file(request);

    return chooser.wait(&call, buffer);
}

pub fn cancel(chooser: *FileChooser) void {
    assert(chooser.wake >= 0);

    chooser.cancel_requested.store(true, .seq_cst);

    const signal: [wake_bytes]u8 = std.mem.toBytes(@as(u64, 1));

    sys.write_all(chooser.wake, &signal) catch |err| switch (err) {
        error.Failed, error.Interrupted, error.WouldBlock => return,
    };
}

fn cancel_take(chooser: *FileChooser) bool {
    assert(chooser.running.load(.seq_cst));
    assert(chooser.wake >= 0);

    return chooser.cancel_requested.swap(false, .seq_cst);
}

fn wake_drain(chooser: *FileChooser) void {
    assert(chooser.running.load(.seq_cst));
    assert(chooser.wake >= 0);

    var counter: [wake_bytes]u8 = undefined;

    _ = sys.read(chooser.wake, &counter) catch |err| switch (err) {
        error.Failed, error.Interrupted, error.WouldBlock => return,
    };
}

fn subscribe(chooser: *FileChooser, call: *const Call) PlatformError!void {
    assert(chooser.client.is_connected());
    assert(call.owner_length == 0);

    var storage: [portal.rule_bytes_max]u8 = undefined;

    try chooser.add_match(portal.owner_match_rule);
    try chooser.add_match(portal.response_match_rule(&storage, call.handle_slice()));
}

fn add_match(chooser: *FileChooser, rule: []const u8) PlatformError!void {
    assert(chooser.client.is_connected());
    assert(rule.len <= portal.rule_bytes_max);

    var storage: [portal.add_match_bytes_max]u8 = undefined;
    var writer = wire.Writer.init(&storage);

    portal.write_add_match(&writer, rule) catch return error.ChooserFailed;

    const options = portal.add_match_message(chooser.client.next_serial());

    _ = chooser.client.send(options, writer.bytes()) catch return error.ChooserFailed;
}

fn send_open_file(chooser: *FileChooser, request: *const Request) PlatformError!u32 {
    assert(chooser.client.is_connected());
    assert(request.filters.len <= portal.filter_count_max);

    var writer = wire.Writer.init(&chooser.body);

    portal.write_open_file(&writer, request) catch return error.ChooserFailed;

    const serial = chooser.client.next_serial();

    _ = chooser.client.send(portal.open_file_message(serial), writer.bytes()) catch {
        return error.ChooserFailed;
    };

    assert(serial > 0);

    return serial;
}

fn wait(chooser: *FileChooser, call: *Call, buffer: []u8) Error!Outcome {
    assert(call.serial > 0);
    assert(buffer.len > 0);

    var round: u32 = 0;

    while (round < wait_rounds_max) : (round += 1) {
        switch (try chooser.step(call, buffer)) {
            .finished => |outcome| return outcome,
            .pending => {},
        }
    }

    return error.ChooserFailed;
}

fn step(chooser: *FileChooser, call: *Call, buffer: []u8) Error!Step {
    assert(chooser.client.is_connected());
    assert(call.serial > 0);
    assert(buffer.len > 0);

    const message = chooser.client.take_message() catch |err| switch (err) {
        error.Incomplete => switch (try chooser.receive()) {
            .cancelled => {
                chooser.close(call) catch |failure| switch (failure) {
                    error.ChooserFailed => {},
                };

                return .{ .finished = .cancelled };
            },
            .pending => return .pending,
        },
        else => return error.ChooserFailed,
    };

    return chooser.dispatch(call, &message, buffer);
}

fn receive(chooser: *FileChooser) PlatformError!Wake {
    assert(chooser.client.is_connected());
    assert(chooser.wake >= 0);

    const socket = chooser.client.descriptor() orelse return error.ChooserFailed;

    var descriptors = [_]linux.pollfd{
        .{ .events = linux.POLL.IN, .fd = socket, .revents = 0 },
        .{ .events = linux.POLL.IN, .fd = chooser.wake, .revents = 0 },
    };

    const raw = linux.poll(&descriptors, descriptors.len, -1);

    switch (linux.errno(raw)) {
        .SUCCESS => {},
        .INTR => return .pending,
        else => return error.ChooserFailed,
    }

    if (descriptors[1].revents != 0) {
        chooser.wake_drain();

        if (chooser.cancel_take()) return .cancelled;
    }

    if (descriptors[0].revents != 0) {
        _ = chooser.client.fill(true) catch return error.ChooserFailed;
    }

    return .pending;
}

fn dispatch(
    chooser: *FileChooser,
    call: *Call,
    message: *const Client.Message,
    buffer: []u8,
) Error!Step {
    assert(call.serial > 0);
    assert(buffer.len > 0);

    switch (message.header.kind) {
        .error_reply => return error.ChooserFailed,
        .method_return => {
            if (message.header.reply_serial == call.serial) try chooser.adopt(call, message);

            return .pending;
        },
        .signal => return call.respond(message, buffer),
        .invalid, .method_call => return .pending,
    }
}

fn adopt(chooser: *FileChooser, call: *Call, message: *const Client.Message) PlatformError!void {
    assert(message.header.kind == .method_return);
    assert(message.header.reply_serial == call.serial);

    const handle = portal.parse_handle(message) catch return error.ChooserFailed;

    try call.owner_set(message.header.sender);

    if (std.mem.eql(u8, handle, call.handle_slice())) return;

    call.handle_set(handle);

    var storage: [portal.rule_bytes_max]u8 = undefined;

    try chooser.add_match(portal.response_match_rule(&storage, call.handle_slice()));
}

fn close(chooser: *FileChooser, call: *const Call) error{ChooserFailed}!void {
    assert(chooser.client.is_connected());
    assert(call.serial > 0);

    const serial = chooser.client.next_serial();
    const options = portal.close_message(serial, call.handle_slice());

    _ = chooser.client.send(options, &.{}) catch return error.ChooserFailed;
    _ = chooser.client.wait_for_reply(serial) catch return error.ChooserFailed;
}

fn decode(uri: []const u8, buffer: []u8) Error![]const u8 {
    assert(uri.len > 0);
    assert(buffer.len > 0);

    const path = portal.decode_file_uri(uri, buffer) catch |err| switch (err) {
        error.PathTooLong => return error.PathTooLong,
        error.UriInvalid => return error.ChooserFailed,
        error.UriUnsupported => return error.UriUnsupported,
    };

    assert(path.len > 0);

    return path;
}

const testing = std.testing;

const live_pause_seconds: i64 = 5;

const live_request: Request = .{
    .filters = &.{.{ .mime_types = &.{ "image/png", "image/jpeg" }, .name = "Images" }},
    .title = "umbra live test",
};

const Worker = struct {
    buffer: [interface.path_bytes_max]u8,
    chooser: *FileChooser,
    result: Error!Outcome,

    fn run(worker: *Worker) void {
        assert(worker.chooser.wake >= 0);

        worker.result = worker.chooser.open_file(&live_request, &worker.buffer);
    }
};

fn live_enabled() bool {
    const value = testing.environ.getPosix("UMBRA_PORTAL_LIVE") orelse return false;

    return std.mem.eql(u8, value, "1");
}

test open_file {
    const chooser = try testing.allocator.create(FileChooser);
    defer testing.allocator.destroy(chooser);

    try chooser.init();
    defer chooser.deinit();

    const request: Request = .{
        .filters = &.{.{ .mime_types = &.{}, .name = "Images" }},
        .title = "Choose a background",
    };

    var buffer: [interface.path_bytes_max]u8 = undefined;

    try testing.expectError(error.MimeTypesEmpty, chooser.open_file(&request, &buffer));
    try testing.expect(!chooser.client.is_connected());
}

test cancel {
    const chooser = try testing.allocator.create(FileChooser);
    defer testing.allocator.destroy(chooser);

    try chooser.init();
    defer chooser.deinit();

    var buffer: [interface.path_bytes_max]u8 = undefined;

    chooser.cancel();

    const outcome = try chooser.open_file(&.{ .title = "Choose a background" }, &buffer);

    try testing.expectEqual(@as(Outcome, .cancelled), outcome);
    try testing.expect(!chooser.cancel_requested.load(.seq_cst));
    try testing.expect(!chooser.client.is_connected());
}

test "a live portal returns the expected request handle and closes the dialog on cancel" {
    if (!live_enabled()) return error.SkipZigTest;

    const chooser = try testing.allocator.create(FileChooser);
    defer testing.allocator.destroy(chooser);

    try chooser.init();
    defer chooser.deinit();

    const busy = chooser.running.swap(true, .seq_cst);
    defer chooser.running.store(false, .seq_cst);

    try testing.expect(!busy);
    try chooser.client.connect();
    defer chooser.client.disconnect();

    var call: Call = undefined;
    var expected: [portal.handle_bytes_max]u8 = undefined;
    var buffer: [interface.path_bytes_max]u8 = undefined;

    try call.init(chooser.client.name());

    const length = call.handle_length;

    @memcpy(expected[0..length], call.handle_slice());

    try chooser.subscribe(&call);

    call.serial = try chooser.send_open_file(&live_request);

    var round: u32 = 0;

    while (round < Client.read_attempts_max) : (round += 1) {
        if (call.owner_length > 0) break;

        try testing.expectEqual(Step.pending, try chooser.step(&call, &buffer));
    }

    try testing.expect(call.owner_length > 0);
    try testing.expectEqualStrings(expected[0..length], call.handle_slice());

    std.debug.print("request handle {s} from {s}\n", .{ call.handle_slice(), call.owner_slice() });

    try std.Io.sleep(testing.io, .fromSeconds(live_pause_seconds), .awake);

    chooser.cancel();

    try testing.expectEqual(@as(Outcome, .cancelled), try chooser.wait(&call, &buffer));
}

test "a live portal call on a worker thread ends when another thread cancels it" {
    if (!live_enabled()) return error.SkipZigTest;

    const chooser = try testing.allocator.create(FileChooser);
    defer testing.allocator.destroy(chooser);

    try chooser.init();
    defer chooser.deinit();

    const worker = try testing.allocator.create(Worker);
    defer testing.allocator.destroy(worker);

    worker.chooser = chooser;
    worker.result = error.ChooserFailed;

    const thread = try std.Thread.spawn(.{}, Worker.run, .{worker});

    try std.Io.sleep(testing.io, .fromSeconds(live_pause_seconds), .awake);

    chooser.cancel();
    thread.join();

    try testing.expectEqual(@as(Outcome, .cancelled), try worker.result);
    try testing.expect(!chooser.client.is_connected());
}
