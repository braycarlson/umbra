const std = @import("std");

const Client = @import("dbus/client.zig");
const fuzz = @import("../../testing/fuzz.zig");
const portal = @import("portal.zig");
const wire = @import("dbus/wire.zig");

const Allocator = std.mem.Allocator;
const assert = std.debug.assert;

pub const body_bytes_max: u32 = 4096;
pub const entry_count_max: u32 = 6;
pub const path_bytes_max: u32 = 96;
pub const uri_bytes_max: u32 = 3 * path_bytes_max + 32;

const Expected = struct {
    code: u32,
    uri: []const u8,
};

const Kind = enum {
    boolean,
    bytes,
    choices,
    filter_current,
    nested,
    number,
    short,
    text,
};

const keys = [_][]const u8{ "choices", "current_filter", "other", "writable" };
const prefixes = [_][]const u8{ "file://", "file://localhost", "FILE://LOCALHOST", "File://" };

comptime {
    assert(body_bytes_max > wire.header_bytes_min);
    assert(entry_count_max < portal.entry_count_max);
    assert(uri_bytes_max < body_bytes_max);
    assert(keys.len > 1);
    assert(prefixes.len > 1);
}

pub fn main(gpa: Allocator, args: fuzz.Arguments) !void {
    _ = gpa;

    assert(args.events_max >= 1);

    var prng = std.Random.DefaultPrng.init(args.seed);
    const random = prng.random();

    var event: u32 = 0;

    while (event < args.events_max) : (event += 1) {
        try check_response(random);
        try check_uri(random);
    }

    assert(event == args.events_max);
}

fn check_response(random: std.Random) !void {
    var storage: [body_bytes_max]u8 = undefined;
    var uri_storage: [uri_bytes_max]u8 = undefined;
    var writer = wire.Writer.init(&storage);

    const expected = try build_response(random, &writer, &uri_storage);
    const body = storage[0..writer.length];

    check_parsed(body, expected);
    check_mislabeled(body);
    corrupt(random, body);

    const length = random.uintAtMost(usize, body.len);

    check_survives(body[0..length]);
}

fn build_response(random: std.Random, writer: *wire.Writer, uri_storage: []u8) !Expected {
    assert(writer.length == 0);
    assert(uri_storage.len == uri_bytes_max);

    const codes = [_]u32{ portal.response_success, portal.response_cancelled, 2, random.int(u32) };
    const code = fuzz.random_from_slice(random, u32, &codes);
    const count = random.uintAtMost(u32, entry_count_max);
    const position = random.uintAtMost(u32, count);

    var expected: Expected = .{ .code = code, .uri = "" };

    try writer.put_u32(code);

    const results = try writer.open_array(wire.align_of(wire.code_dict_entry));

    var entry: u32 = 0;

    while (entry < count) : (entry += 1) {
        try writer.pad_to(wire.align_of(wire.code_dict_entry));

        if (entry == position) {
            try writer.put_string("uris");

            expected.uri = try put_uris(random, writer, uri_storage);
        } else {
            try writer.put_string(fuzz.random_from_slice(random, []const u8, &keys));
            try put_value(random, writer, fuzz.random_enum_uniform(random, Kind));
        }
    }

    try writer.close_array(results);

    assert(writer.length <= body_bytes_max);

    return expected;
}

fn put_uris(random: std.Random, writer: *wire.Writer, uri_storage: []u8) ![]const u8 {
    assert(uri_storage.len == uri_bytes_max);
    assert(writer.length <= body_bytes_max);

    try writer.put_signature("as");

    const uris = try writer.open_array(wire.align_of(wire.code_string));
    const count = random.uintAtMost(u32, 3);

    if (count == 0) {
        try writer.close_array(uris);

        return "";
    }

    var raw_storage: [path_bytes_max]u8 = undefined;

    const first = try encode(random, random_path(random, &raw_storage), uri_storage);

    try writer.put_string(first);

    var index: u32 = 1;

    while (index < count) : (index += 1) {
        try writer.put_string("file:///other");
    }

    try writer.close_array(uris);

    assert(first.len > 0);

    return first;
}

fn put_value(random: std.Random, writer: *wire.Writer, kind: Kind) !void {
    assert(writer.length <= body_bytes_max);

    switch (kind) {
        .boolean => {
            try writer.put_signature("b");
            try writer.put_bool(random.boolean());
        },
        .bytes => {
            var noise: [16]u8 = undefined;

            try writer.put_signature("ay");

            const bytes = try writer.open_array(wire.align_of(wire.code_byte));

            try writer.put_slice(fuzz.random_bytes(random, &noise));
            try writer.close_array(bytes);
        },
        .choices => try put_choices(random, writer),
        .filter_current => try put_filter_current(random, writer),
        .nested => {
            try writer.put_signature("v");
            try writer.put_signature("(sv)");
            try writer.pad_to(wire.align_of(wire.code_struct));
            try writer.put_string("key");
            try writer.put_signature("y");
            try writer.put_byte(random.int(u8));
        },
        .number => {
            try writer.put_signature("t");
            try writer.put_u64(random.int(u64));
        },
        .short => {
            try writer.put_signature("q");
            try writer.pad_to(2);
            try writer.put_byte(random.int(u8));
            try writer.put_byte(random.int(u8));
        },
        .text => {
            try writer.put_signature("s");
            try writer.put_string("text");
        },
    }

    assert(writer.length <= body_bytes_max);
}

fn put_choices(random: std.Random, writer: *wire.Writer) !void {
    assert(writer.length <= body_bytes_max);

    try writer.put_signature("a(ss)");

    const choices = try writer.open_array(wire.align_of(wire.code_struct));
    const count = random.uintAtMost(u32, 2);

    var index: u32 = 0;

    while (index < count) : (index += 1) {
        try writer.pad_to(wire.align_of(wire.code_struct));
        try writer.put_string("encoding");
        try writer.put_string("utf8");
    }

    try writer.close_array(choices);

    assert(index == count);
}

fn put_filter_current(random: std.Random, writer: *wire.Writer) !void {
    assert(writer.length <= body_bytes_max);

    try writer.put_signature("(sa(us))");
    try writer.pad_to(wire.align_of(wire.code_struct));
    try writer.put_string("Images");

    const patterns = try writer.open_array(wire.align_of(wire.code_struct));
    const count = random.uintAtMost(u32, 2);

    var index: u32 = 0;

    while (index < count) : (index += 1) {
        try writer.pad_to(wire.align_of(wire.code_struct));
        try writer.put_u32(portal.mime_type_kind);
        try writer.put_string("image/png");
    }

    try writer.close_array(patterns);

    assert(index == count);
}

fn check_parsed(body: []const u8, expected: Expected) void {
    assert(body.len <= body_bytes_max);
    assert(expected.uri.len <= uri_bytes_max);

    const message = signal_of(body, portal.response_signature);

    const response = portal.parse_response(&message) catch |err| switch (err) {
        error.Malformed => {
            assert(expected.code == portal.response_success);
            assert(expected.uri.len == 0);

            return;
        },
        error.Overflow, error.Truncated, error.UnsupportedEndian => unreachable,
    };

    switch (response) {
        .cancelled => assert(expected.code == portal.response_cancelled),
        .chosen => |uri| {
            assert(expected.code == portal.response_success);
            assert(std.mem.eql(u8, uri, expected.uri));
        },
        .failed => {
            assert(expected.code != portal.response_success);
            assert(expected.code != portal.response_cancelled);
        },
    }
}

fn check_mislabeled(body: []const u8) void {
    assert(body.len <= body_bytes_max);

    const message = signal_of(body, "ua{ss}");

    _ = portal.parse_response(&message) catch |err| switch (err) {
        error.Malformed => return,
        error.Overflow, error.Truncated, error.UnsupportedEndian => unreachable,
    };

    unreachable;
}

fn check_survives(body: []const u8) void {
    assert(body.len <= body_bytes_max);

    const message = signal_of(body, portal.response_signature);

    const response = portal.parse_response(&message) catch |err| switch (err) {
        error.Malformed, error.Overflow, error.Truncated, error.UnsupportedEndian => return,
    };

    switch (response) {
        .cancelled, .failed => {},
        .chosen => |uri| {
            assert(uri.len > 0);
            assert(@intFromPtr(uri.ptr) >= @intFromPtr(body.ptr));
            assert(@intFromPtr(uri.ptr) + uri.len <= @intFromPtr(body.ptr) + body.len);
        },
    }
}

fn check_uri(random: std.Random) !void {
    var raw_storage: [path_bytes_max]u8 = undefined;
    var uri_storage: [uri_bytes_max]u8 = undefined;
    var decoded_storage: [path_bytes_max]u8 = undefined;

    const raw = random_path(random, &raw_storage);
    const uri = try encode(random, raw, &uri_storage);
    const decoded = try portal.decode_file_uri(uri, &decoded_storage);

    assert(std.mem.eql(u8, decoded, raw));

    corrupt(random, uri);

    const mutated = portal.decode_file_uri(uri, &decoded_storage) catch |err| switch (err) {
        error.PathTooLong, error.UriInvalid, error.UriUnsupported => return,
    };

    assert(mutated.len <= uri.len);
    assert(mutated[0] == '/');
    assert(std.mem.findScalar(u8, mutated, 0) == null);
}

fn random_path(random: std.Random, storage: []u8) []const u8 {
    assert(storage.len == path_bytes_max);

    const length = 1 + random.uintLessThan(usize, storage.len);
    const path = storage[0..length];

    random.bytes(path);

    path[0] = '/';

    for (path) |*byte| {
        if (byte.* == 0) byte.* = '/';
    }

    assert(path[0] == '/');

    return path;
}

fn encode(random: std.Random, raw: []const u8, storage: []u8) ![]u8 {
    assert(raw.len > 0);
    assert(raw[0] == '/');
    assert(storage.len == uri_bytes_max);

    var writer: std.Io.Writer = .fixed(storage);

    try writer.writeAll(fuzz.random_from_slice(random, []const u8, &prefixes));
    try std.Uri.Component.formatPath(.{ .raw = raw }, &writer);

    const result = writer.buffered();

    assert(result.len > raw.len);

    return result;
}

fn signal_of(body: []const u8, signature: []const u8) Client.Message {
    assert(body.len <= body_bytes_max);
    assert(signature.len > 0);

    var header = wire.Header.empty();

    header.body_length = @intCast(body.len);
    header.kind = .signal;
    header.signature = signature;

    return .{ .body = body, .header = header };
}

fn corrupt(random: std.Random, bytes: []u8) void {
    assert(bytes.len <= body_bytes_max);

    if (bytes.len == 0) {
        return;
    }

    const mutations = random.uintLessThan(u8, 4);

    var index: u8 = 0;

    while (index < mutations) : (index += 1) {
        const offset = random.uintLessThan(usize, bytes.len);

        assert(offset < bytes.len);

        bytes[offset] = random.int(u8);
    }
}

const testing = std.testing;

test "portal fuzzer survives a fixed seed" {
    try main(testing.allocator, .{ .events_max = fuzz.events_max_smoke, .seed = 123 });
}

test "a corrupted uris entry never yields a path outside the body" {
    const body = [_]u8{ 0, 0, 0, 0, 16, 0, 0, 0, 4, 0, 0, 0, 'u', 'r', 'i', 's', 0, 2, 'a', 's' };

    check_survives(&body);
}
