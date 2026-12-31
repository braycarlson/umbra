const std = @import("std");

const Client = @import("dbus.zig").Client;
const interface = @import("../interface.zig");
const variant = @import("dbus.zig").variant;
const wire = @import("dbus.zig").wire;

const assert = std.debug.assert;

pub const CapacityError = error{
    FiltersExhausted,
    MimeTypeTooLong,
    MimeTypesExhausted,
    NameTooLong,
    ParentTooLong,
    PathTooLong,
    TitleTooLong,
};

pub const DecodeError = error{
    PathTooLong,
    UriInvalid,
    UriUnsupported,
};

pub const RequestError = error{
    DirectoryFiltered,
    MimeTypeEmpty,
    MimeTypeInvalid,
    MimeTypesEmpty,
    NameEmpty,
    NameInvalid,
    ParentInvalid,
    TitleInvalid,
};

pub const Filter = struct {
    mime_types: []const []const u8,
    name: []const u8,

    pub fn validate(filter: *const Filter) (CapacityError || RequestError)!void {
        assert(filter.name.len <= std.math.maxInt(u32));
        assert(filter.mime_types.len <= std.math.maxInt(u32));

        if (filter.name.len == 0) return error.NameEmpty;
        if (filter.name.len > filter_name_bytes_max) return error.NameTooLong;
        if (!interface.is_valid_text(filter.name)) return error.NameInvalid;
        if (filter.mime_types.len == 0) return error.MimeTypesEmpty;
        if (filter.mime_types.len > mime_type_count_max) return error.MimeTypesExhausted;

        for (filter.mime_types) |mime_type| {
            if (mime_type.len == 0) return error.MimeTypeEmpty;
            if (mime_type.len > mime_type_bytes_max) return error.MimeTypeTooLong;
            if (!interface.is_valid_text(mime_type)) return error.MimeTypeInvalid;
        }
    }
};

pub const Request = struct {
    directory: bool = false,
    filters: []const Filter = &.{},
    parent: []const u8 = "",
    title: []const u8,

    pub fn validate(request: *const Request) (CapacityError || RequestError)!void {
        assert(request.title.len <= std.math.maxInt(u32));
        assert(request.filters.len <= std.math.maxInt(u32));

        if (request.title.len > title_bytes_max) return error.TitleTooLong;
        if (!interface.is_valid_text(request.title)) return error.TitleInvalid;
        if (request.parent.len > parent_bytes_max) return error.ParentTooLong;
        if (!interface.is_valid_text(request.parent)) return error.ParentInvalid;
        if (request.filters.len > filter_count_max) return error.FiltersExhausted;

        if (request.directory) {
            if (request.filters.len > 0) return error.DirectoryFiltered;
        }

        for (request.filters) |*filter| {
            try filter.validate();
        }
    }
};

pub const Response = union(enum) {
    cancelled,
    chosen: []const u8,
    failed,
};

const Frame = struct {
    index: u32,
    signature: []const u8,
};

pub const add_match_bytes_max: u32 = rule_bytes_max + 8;
pub const body_bytes_max: u32 = 32 * 1024;
pub const bus_name = "org.freedesktop.DBus";
pub const bus_path = "/org/freedesktop/DBus";
pub const entry_count_max: u32 = 64;
pub const file_chooser_interface = "org.freedesktop.portal.FileChooser";
pub const filter_count_max: u32 = 8;
pub const filter_name_bytes_max: u32 = 63;
pub const filters_signature = "a(sa(us))";
pub const handle_bytes_max: u32 = 256;
pub const handle_token = "umbra";
pub const mime_type_bytes_max: u32 = 255;
pub const mime_type_count_max: u32 = 8;
pub const mime_type_kind: u32 = 1;
pub const open_file_signature = "ssa{sv}";
pub const owner_changed_member = "NameOwnerChanged";

pub const owner_match_rule = "type='signal',sender='" ++ bus_name ++
    "',interface='" ++ bus_name ++
    "',member='" ++ owner_changed_member ++
    "',arg0='" ++ service_name ++ "'";

pub const parent_bytes_max: u32 = 127;
pub const request_interface = "org.freedesktop.portal.Request";
pub const request_path_prefix = "/org/freedesktop/portal/desktop/request/";
pub const response_cancelled: u32 = 1;
pub const response_member = "Response";
pub const response_signature = "ua{sv}";
pub const response_success: u32 = 0;
pub const rule_bytes_max: u32 = 512;
pub const service_name = "org.freedesktop.portal.Desktop";
pub const service_path = "/org/freedesktop/portal/desktop";
pub const skip_steps_max: u32 = 2 * wire.body_bytes_max;
pub const title_bytes_max: u32 = 127;
pub const uri_scheme = "file:";
const overhead_bytes_max: u32 = 64;

const response_rule_head = "type='signal',sender='" ++ service_name ++
    "',interface='" ++ request_interface ++
    "',member='" ++ response_member ++
    "',path='";

comptime {
    const text_bytes_max = parent_bytes_max + title_bytes_max + filter_count_max *
        (filter_name_bytes_max + mime_type_count_max * mime_type_bytes_max);

    const item_count_max = 6 + filter_count_max + filter_count_max * mime_type_count_max;

    assert(text_bytes_max + item_count_max * overhead_bytes_max <= body_bytes_max);
    assert(body_bytes_max <= Client.send_bytes_max - Client.header_bytes_max);
    assert(request_path_prefix.len + Client.name_bytes_max + handle_token.len <= handle_bytes_max);
    assert(response_rule_head.len + handle_bytes_max + 1 <= rule_bytes_max);
    assert(owner_match_rule.len <= rule_bytes_max);
    assert(add_match_bytes_max <= Client.send_bytes_max - Client.header_bytes_max);
    assert(skip_steps_max > wire.body_bytes_max + wire.signature_bytes_max);
    assert(entry_count_max > 0);
    assert(mime_type_kind == 1);
    assert(response_success != response_cancelled);
}

pub fn write_open_file(writer: *wire.Writer, request: *const Request) wire.Error!void {
    assert(writer.length == 0);
    assert(request.filters.len <= filter_count_max);

    if (request.directory) assert(request.filters.len == 0);

    try writer.put_string(request.parent);
    try writer.put_string(request.title);

    const options = try writer.open_array(wire.align_of(wire.code_dict_entry));

    try variant.put_dict_entry_string(writer, "handle_token", handle_token);

    if (request.directory) {
        try variant.put_dict_entry_bool(writer, "directory", true);
    }

    if (request.filters.len > 0) {
        try write_filters(writer, request.filters);
    }

    try writer.close_array(options);
}

fn write_filters(writer: *wire.Writer, filters: []const Filter) wire.Error!void {
    assert(filters.len > 0);
    assert(filters.len <= filter_count_max);

    try writer.pad_to(wire.align_of(wire.code_dict_entry));
    try writer.put_string("filters");
    try writer.put_signature(filters_signature);

    const outer = try writer.open_array(wire.align_of(wire.code_struct));

    for (filters) |*filter| {
        try writer.pad_to(wire.align_of(wire.code_struct));
        try writer.put_string(filter.name);

        const inner = try writer.open_array(wire.align_of(wire.code_struct));

        for (filter.mime_types) |mime_type| {
            try writer.pad_to(wire.align_of(wire.code_struct));
            try writer.put_u32(mime_type_kind);
            try writer.put_string(mime_type);
        }

        try writer.close_array(inner);
    }

    try writer.close_array(outer);
}

pub fn write_add_match(writer: *wire.Writer, rule: []const u8) wire.Error!void {
    assert(writer.length == 0);
    assert(rule.len > 0);
    assert(rule.len <= rule_bytes_max);

    try writer.put_string(rule);
}

pub fn open_file_message(serial: u32) wire.MessageOptions {
    assert(serial > 0);

    const result: wire.MessageOptions = .{
        .destination = service_name,
        .interface = file_chooser_interface,
        .kind = .method_call,
        .member = "OpenFile",
        .path = service_path,
        .serial = serial,
        .signature = open_file_signature,
    };

    assert(result.serial == serial);

    return result;
}

pub fn add_match_message(serial: u32) wire.MessageOptions {
    assert(serial > 0);

    const result: wire.MessageOptions = .{
        .destination = bus_name,
        .interface = bus_name,
        .kind = .method_call,
        .member = "AddMatch",
        .path = bus_path,
        .serial = serial,
        .signature = "s",
    };

    assert(result.serial == serial);

    return result;
}

pub fn close_message(serial: u32, handle: []const u8) wire.MessageOptions {
    assert(serial > 0);
    assert(is_handle(handle));

    const result: wire.MessageOptions = .{
        .destination = service_name,
        .interface = request_interface,
        .kind = .method_call,
        .member = "Close",
        .path = handle,
        .serial = serial,
    };

    assert(result.serial == serial);

    return result;
}

pub fn response_match_rule(buffer: *[rule_bytes_max]u8, handle: []const u8) []const u8 {
    assert(is_handle(handle));
    assert(handle.len <= handle_bytes_max);

    const length = response_rule_head.len + handle.len + 1;

    @memcpy(buffer[0..response_rule_head.len], response_rule_head);
    @memcpy(buffer[response_rule_head.len .. length - 1], handle);

    buffer[length - 1] = '\'';

    const result = buffer[0..length];

    assert(std.mem.endsWith(u8, result[0 .. length - 1], handle));

    return result;
}

pub fn request_path(buffer: *[handle_bytes_max]u8, unique_name: []const u8) ?[]const u8 {
    assert(unique_name.len <= Client.name_bytes_max);

    if (unique_name.len < 2) return null;
    if (unique_name[0] != ':') return null;

    const sender = unique_name[1..];
    const separator = request_path_prefix.len + sender.len;
    const length = separator + 1 + handle_token.len;

    assert(length <= handle_bytes_max);

    @memcpy(buffer[0..request_path_prefix.len], request_path_prefix);

    for (sender, buffer[request_path_prefix.len..separator]) |byte, *target| {
        target.* = if (byte == '.') '_' else byte;

        if (!is_element_byte(target.*)) return null;
    }

    buffer[separator] = '/';

    @memcpy(buffer[separator + 1 .. length], handle_token);

    const result = buffer[0..length];

    assert(is_handle(result));

    return result;
}

pub fn is_handle(path: []const u8) bool {
    if (path.len == 0) return false;
    if (path.len > handle_bytes_max) return false;
    if (path[0] != '/') return false;
    if (path.len == 1) return true;
    if (path[path.len - 1] == '/') return false;

    var previous: u8 = '/';

    for (path[1..]) |byte| {
        if (byte == '/') {
            if (previous == '/') return false;
        } else {
            if (!is_element_byte(byte)) return false;
        }

        previous = byte;
    }

    return true;
}

fn is_element_byte(byte: u8) bool {
    if (byte == '_') return true;
    return std.ascii.isAlphanumeric(byte);
}

pub fn parse_handle(message: *const Client.Message) wire.Error![]const u8 {
    assert(message.header.kind == .method_return);
    assert(message.body.len <= wire.body_bytes_max);

    if (!std.mem.eql(u8, message.header.signature, "o")) return error.Malformed;

    var reader = wire.Reader.init(message.body);

    const handle = try reader.take_string();
    if (!is_handle(handle)) return error.Malformed;

    assert(handle.len <= handle_bytes_max);

    return handle;
}

pub fn is_owner_lost(message: *const Client.Message, owner: []const u8) bool {
    assert(owner.len > 0);
    assert(message.body.len <= wire.body_bytes_max);

    const header = &message.header;

    if (header.kind != .signal) return false;
    if (!std.mem.eql(u8, header.sender, bus_name)) return false;
    if (!std.mem.eql(u8, header.interface, bus_name)) return false;
    if (!std.mem.eql(u8, header.member, owner_changed_member)) return false;
    if (!std.mem.eql(u8, header.signature, "sss")) return false;

    var reader = wire.Reader.init(message.body);

    const name = reader.take_string() catch |err| switch (err) {
        error.Malformed, error.Overflow, error.Truncated, error.UnsupportedEndian => return false,
    };

    const previous = reader.take_string() catch |err| switch (err) {
        error.Malformed, error.Overflow, error.Truncated, error.UnsupportedEndian => return false,
    };

    if (!std.mem.eql(u8, name, service_name)) return false;

    return std.mem.eql(u8, previous, owner);
}

pub fn parse_response(message: *const Client.Message) wire.Error!Response {
    assert(message.body.len <= wire.body_bytes_max);
    assert(message.header.kind == .signal);

    if (!std.mem.eql(u8, message.header.signature, response_signature)) return error.Malformed;

    var reader = wire.Reader.init(message.body);

    const code = try reader.take_u32();
    const uri = try take_results(&reader);

    if (reader.remaining() > 0) return error.Malformed;
    if (code == response_cancelled) return .cancelled;
    if (code != response_success) return .failed;
    if (uri.len == 0) return error.Malformed;

    assert(uri.len <= message.body.len);

    return .{ .chosen = uri };
}

fn take_results(reader: *wire.Reader) wire.Error![]const u8 {
    assert(reader.offset <= reader.buffer.len);
    assert(reader.buffer.len <= wire.body_bytes_max);

    const end = try array_end(reader, wire.align_of(wire.code_dict_entry));

    var uri: []const u8 = "";
    var entry: u32 = 0;

    while (entry < entry_count_max) : (entry += 1) {
        if (reader.offset >= end) break;

        try reader.skip_to(wire.align_of(wire.code_dict_entry));

        const key = try reader.take_string();
        const signature = try reader.take_signature();

        if (std.mem.eql(u8, key, "uris")) {
            uri = try take_uris(reader, signature);
        } else {
            try skip_value(reader, signature);
        }
    }

    if (reader.offset != end) return error.Malformed;

    return uri;
}

fn take_uris(reader: *wire.Reader, signature: []const u8) wire.Error![]const u8 {
    assert(signature.len <= wire.signature_bytes_max);
    assert(reader.offset <= reader.buffer.len);

    if (!std.mem.eql(u8, signature, "as")) {
        try skip_value(reader, signature);

        return "";
    }

    const end = try array_end(reader, wire.align_of(wire.code_string));

    if (reader.offset == end) return "";

    const first = try reader.take_string();

    if (reader.offset > end) return error.Malformed;

    reader.offset = end;

    assert(reader.offset <= reader.buffer.len);

    return first;
}

fn array_end(reader: *wire.Reader, element_alignment: u32) wire.Error!u32 {
    assert(element_alignment == 1 or element_alignment == 2 or
        element_alignment == 4 or element_alignment == 8);

    const length = try reader.take_u32();
    if (length > wire.array_bytes_max) return error.Malformed;

    try reader.skip_to(element_alignment);

    if (length > reader.remaining()) return error.Truncated;

    const result = reader.offset + length;

    assert(result <= reader.buffer.len);

    return result;
}

fn skip_value(reader: *wire.Reader, signature: []const u8) wire.Error!void {
    assert(signature.len <= wire.signature_bytes_max);
    assert(reader.buffer.len <= wire.body_bytes_max);

    if (!is_single_type(signature)) return error.Malformed;

    var frames: [wire.nesting_max]Frame = undefined;
    var depth: u32 = 1;
    var step: u32 = 0;

    frames[0] = .{ .index = 0, .signature = signature };

    while (step < skip_steps_max) : (step += 1) {
        if (depth == 0) return;

        const frame = &frames[depth - 1];

        if (frame.index == frame.signature.len) {
            depth -= 1;

            continue;
        }

        const code = frame.signature[frame.index];

        frame.index += 1;

        switch (code) {
            'a' => frame.index = try skip_array(reader, frame.signature, frame.index),
            'v' => {
                if (depth == frames.len) return error.Malformed;

                const inner = try reader.take_signature();
                if (!is_single_type(inner)) return error.Malformed;

                frames[depth] = .{ .index = 0, .signature = inner };
                depth += 1;
            },
            '(' => try reader.skip_to(wire.align_of(wire.code_struct)),
            ')' => {},
            else => try skip_basic(reader, code),
        }
    }

    return error.Malformed;
}

fn skip_array(reader: *wire.Reader, signature: []const u8, element: u32) wire.Error!u32 {
    assert(element > 0);
    assert(signature[element - 1] == 'a');

    const next = try type_end(signature, element);
    const end = try array_end(reader, wire.align_of(signature[element]));

    reader.offset = end;

    assert(next > element);

    return next;
}

fn type_end(signature: []const u8, start: u32) wire.Error!u32 {
    assert(signature.len <= wire.signature_bytes_max);
    assert(start <= signature.len);

    var depth: u32 = 0;
    var index = start;

    while (index < signature.len) : (index += 1) {
        switch (signature[index]) {
            'a' => continue,
            '(', '{' => depth += 1,
            ')', '}' => {
                if (depth == 0) return error.Malformed;

                depth -= 1;
            },
            else => {},
        }

        if (depth == 0) {
            const result = index + 1;

            assert(result <= signature.len);

            return result;
        }
    }

    return error.Malformed;
}

fn is_single_type(signature: []const u8) bool {
    if (signature.len == 0) return false;

    const end = type_end(signature, 0) catch |err| switch (err) {
        error.Malformed, error.Overflow, error.Truncated, error.UnsupportedEndian => return false,
    };

    return end == signature.len;
}

fn skip_basic(reader: *wire.Reader, code: u8) wire.Error!void {
    assert(code != 'a');
    assert(code != 'v');

    switch (code) {
        'y' => _ = try reader.take_byte(),
        'n', 'q' => try skip_short(reader),
        'b', 'h', 'i', 'u' => _ = try reader.take_u32(),
        'd', 't', 'x' => _ = try reader.take_u64(),
        'g' => _ = try reader.take_signature(),
        'o', 's' => _ = try reader.take_string(),
        else => return error.Malformed,
    }
}

fn skip_short(reader: *wire.Reader) wire.Error!void {
    assert(reader.offset <= reader.buffer.len);

    try reader.skip_to(2);

    if (reader.remaining() < 2) return error.Truncated;

    reader.offset += 2;

    assert(reader.offset <= reader.buffer.len);
}

pub fn decode_file_uri(uri: []const u8, buffer: []u8) DecodeError![]const u8 {
    assert(uri.len <= wire.string_bytes_max);
    assert(buffer.len > 0);

    const path = try file_uri_path(uri);
    const result = try percent_decode(path, buffer);

    assert(result.len > 0);
    assert(result[0] == '/');

    return result;
}

fn file_uri_path(uri: []const u8) DecodeError![]const u8 {
    assert(uri.len <= wire.string_bytes_max);

    if (uri.len < uri_scheme.len) return error.UriUnsupported;
    if (!std.ascii.eqlIgnoreCase(uri[0..uri_scheme.len], uri_scheme)) return error.UriUnsupported;

    const rest = uri[uri_scheme.len..];

    if (!std.mem.startsWith(u8, rest, "//")) {
        if (!std.mem.startsWith(u8, rest, "/")) return error.UriInvalid;

        return rest;
    }

    const authority_end = std.mem.findScalarPos(u8, rest, 2, '/') orelse return error.UriInvalid;
    const authority = rest[2..authority_end];

    if (authority.len > 0) {
        if (!std.ascii.eqlIgnoreCase(authority, "localhost")) return error.UriUnsupported;
    }

    const result = rest[authority_end..];

    assert(result[0] == '/');

    return result;
}

fn percent_decode(path: []const u8, buffer: []u8) DecodeError![]const u8 {
    assert(path.len > 0);
    assert(path[0] == '/');
    assert(buffer.len > 0);

    var index: u32 = 0;
    var length: u32 = 0;

    while (length < path.len) : (length += 1) {
        if (index == path.len) break;
        if (length == buffer.len) return error.PathTooLong;

        const byte = path[index];

        if (byte == '%') {
            buffer[length] = try percent_byte(path, index);
            index += 3;
        } else {
            if (!is_path_byte(byte)) return error.UriInvalid;

            buffer[length] = byte;
            index += 1;
        }
    }

    assert(index == path.len);
    assert(length <= path.len);

    return buffer[0..length];
}

fn percent_byte(path: []const u8, index: u32) DecodeError!u8 {
    assert(index < path.len);
    assert(path[index] == '%');

    if (path.len - index < 3) return error.UriInvalid;

    const high = std.fmt.charToDigit(path[index + 1], 16) catch return error.UriInvalid;
    const low = std.fmt.charToDigit(path[index + 2], 16) catch return error.UriInvalid;
    const result = (high << 4) | low;

    if (result == 0) return error.UriInvalid;
    if (result == '/') return error.UriInvalid;

    assert(result >> 4 == high);

    return result;
}

fn is_path_byte(byte: u8) bool {
    if (byte == 0) return false;
    if (byte == '?') return false;
    return byte != '#';
}

const testing = std.testing;

const handle_sample = "/org/freedesktop/portal/desktop/request/1_42/umbra";

const request_sample: Request = .{
    .filters = &.{.{ .mime_types = &.{ "image/png", "image/jpeg" }, .name = "Images" }},
    .parent = "x11:4a00007",
    .title = "Choose a background",
};

const captured_response_hex = "6c040101c400000009000000a900000007017300050000003a312e3735" ++
    "00000001016f00320000002f6f72672f667265656465736b746f702f706f7274616c2f6465736b74" ++
    "6f702f726571756573742f315f34322f756d627261000000000000020173001e0000006f72672e66" ++
    "7265656465736b746f702e706f7274616c2e52657175657374000006017300050000003a312e3432" ++
    "000000080167000675617b73767d00000000000301730008000000526573706f6e73650000000000" ++
    "00000000000000bc0000000e00000063757272656e745f66696c7465720008287361287573292900" ++
    "00000006000000496d6167657300002b0000000100000009000000696d6167652f706e6700000000" ++
    "000000010000000a000000696d6167652f6a7065670000000000000700000063686f696365730005" ++
    "612873732900000000000004000000757269730002617300000000300000002b00000066696c653a" ++
    "2f2f2f746d702f4d7925323050696374757265732f636166254333254139253233312e706e6700";

fn little_endian(comptime value: u32) [4]u8 {
    comptime assert(value <= wire.body_bytes_max);

    return std.mem.toBytes(std.mem.nativeToLittle(u32, value));
}

fn serialize(storage: []u8, options: wire.MessageOptions, body: []const u8) ![]const u8 {
    assert(storage.len > wire.header_bytes_min);
    assert(options.serial > 0);
    assert(body.len < storage.len);

    var writer = wire.Writer.init(storage);

    try wire.write_header(&writer, options, @intCast(body.len));
    try writer.put_slice(body);

    return writer.bytes();
}

fn message_of(bytes: []const u8) !Client.Message {
    assert(bytes.len >= wire.header_bytes_min);

    const frame = try Client.parse_frame(bytes);

    try testing.expectEqual(bytes.len, frame.total);

    return .{ .body = bytes[frame.body_start..frame.total], .header = frame.header };
}

fn signal_of(body: []const u8) Client.Message {
    assert(body.len <= wire.body_bytes_max);

    var header = wire.Header.empty();

    header.body_length = @intCast(body.len);
    header.kind = .signal;
    header.signature = response_signature;

    return .{ .body = body, .header = header };
}

test "an OpenFile call serializes to the bytes the D-Bus specification gives" {
    const body = little_endian(11) ++ "x11:4a00007\x00" ++
        little_endian(19) ++ "Choose a background\x00" ++
        little_endian(123) ++ "\x00\x00\x00\x00" ++
        little_endian(12) ++ "handle_token\x00" ++ "\x01s\x00" ++
        little_endian(5) ++ "umbra\x00" ++ "\x00\x00" ++
        little_endian(7) ++ "filters\x00" ++ "\x09a(sa(us))\x00" ++ "\x00" ++
        little_endian(59) ++ "\x00\x00\x00\x00" ++
        little_endian(6) ++ "Images\x00" ++ "\x00" ++ little_endian(43) ++
        little_endian(1) ++ little_endian(9) ++ "image/png\x00" ++ "\x00\x00\x00\x00\x00\x00" ++
        little_endian(1) ++ little_endian(10) ++ "image/jpeg\x00";

    const expected = "l\x01\x00\x01" ++ little_endian(body.len) ++ little_endian(4) ++
        little_endian(165) ++
        "\x01\x01o\x00" ++ little_endian(31) ++ "/org/freedesktop/portal/desktop\x00" ++
        "\x02\x01s\x00" ++ little_endian(34) ++ "org.freedesktop.portal.FileChooser\x00" ++
        "\x00\x00\x00\x00\x00" ++
        "\x03\x01s\x00" ++ little_endian(8) ++ "OpenFile\x00" ++ "\x00\x00\x00\x00\x00\x00\x00" ++
        "\x06\x01s\x00" ++ little_endian(30) ++ "org.freedesktop.portal.Desktop\x00" ++ "\x00" ++
        "\x08\x01g\x00" ++ "\x07ssa{sv}\x00" ++ "\x00\x00\x00" ++
        body;

    var body_storage: [body_bytes_max]u8 = undefined;
    var writer = wire.Writer.init(&body_storage);

    try write_open_file(&writer, &request_sample);

    var storage: [1024]u8 = undefined;

    const actual = try serialize(&storage, open_file_message(4), writer.bytes());

    try testing.expectEqual(@as(usize, 171), body.len);
    try testing.expectEqualSlices(u8, expected, actual);
}

test "a folder request adds the directory option as a boolean the D-Bus specification lays out" {
    const body = little_endian(11) ++ "x11:4a00007\x00" ++
        little_endian(15) ++ "Choose a folder\x00" ++
        little_endian(56) ++
        little_endian(12) ++ "handle_token\x00" ++ "\x01s\x00" ++
        little_endian(5) ++ "umbra\x00" ++ "\x00\x00" ++
        little_endian(9) ++ "directory\x00" ++ "\x01b\x00" ++ "\x00\x00\x00" ++
        little_endian(1);

    const request: Request = .{
        .directory = true,
        .parent = "x11:4a00007",
        .title = "Choose a folder",
    };

    try request.validate();

    var storage: [body_bytes_max]u8 = undefined;
    var writer = wire.Writer.init(&storage);

    try write_open_file(&writer, &request);

    try testing.expectEqual(@as(usize, 96), body.len);
    try testing.expectEqualSlices(u8, body, writer.bytes());
}

test "an AddMatch call serializes to the bytes the D-Bus specification gives" {
    const response_rule = "type='signal',sender='org.freedesktop.portal.Desktop'," ++
        "interface='org.freedesktop.portal.Request',member='Response'," ++
        "path='/org/freedesktop/portal/desktop/request/1_42/umbra'";

    const owner_rule = "type='signal',sender='org.freedesktop.DBus'," ++
        "interface='org.freedesktop.DBus',member='NameOwnerChanged'," ++
        "arg0='org.freedesktop.portal.Desktop'";

    const header = "\x01\x01o\x00" ++ little_endian(21) ++ "/org/freedesktop/DBus\x00" ++
        "\x00\x00" ++
        "\x02\x01s\x00" ++ little_endian(20) ++ "org.freedesktop.DBus\x00" ++ "\x00\x00\x00" ++
        "\x03\x01s\x00" ++ little_endian(8) ++ "AddMatch\x00" ++ "\x00\x00\x00\x00\x00\x00\x00" ++
        "\x06\x01s\x00" ++ little_endian(20) ++ "org.freedesktop.DBus\x00" ++ "\x00\x00\x00" ++
        "\x08\x01g\x00" ++ "\x01s\x00" ++ "\x00";

    const response_expected = "l\x01\x00\x01" ++ little_endian(response_rule.len + 5) ++
        little_endian(2) ++ little_endian(127) ++ header ++
        little_endian(response_rule.len) ++ response_rule ++ "\x00";

    const owner_expected = "l\x01\x00\x01" ++ little_endian(owner_rule.len + 5) ++
        little_endian(3) ++ little_endian(127) ++ header ++
        little_endian(owner_rule.len) ++ owner_rule ++ "\x00";

    var rule_storage: [rule_bytes_max]u8 = undefined;
    var body_storage: [add_match_bytes_max]u8 = undefined;
    var storage: [1024]u8 = undefined;
    var writer = wire.Writer.init(&body_storage);

    try write_add_match(&writer, response_match_rule(&rule_storage, handle_sample));

    const response_actual = try serialize(&storage, add_match_message(2), writer.bytes());

    try testing.expectEqual(@as(usize, 172), response_rule.len);
    try testing.expectEqualSlices(u8, response_expected, response_actual);

    writer.reset();

    try write_add_match(&writer, owner_match_rule);

    const owner_actual = try serialize(&storage, add_match_message(3), writer.bytes());

    try testing.expectEqualSlices(u8, owner_expected, owner_actual);
}

test "a Close call serializes to the bytes the D-Bus specification gives" {
    const expected = "l\x01\x00\x01" ++ little_endian(0) ++ little_endian(5) ++
        little_endian(159) ++
        "\x01\x01o\x00" ++ little_endian(50) ++
        "/org/freedesktop/portal/desktop/request/1_42/umbra\x00" ++ "\x00\x00\x00\x00\x00" ++
        "\x02\x01s\x00" ++ little_endian(30) ++ "org.freedesktop.portal.Request\x00" ++ "\x00" ++
        "\x03\x01s\x00" ++ little_endian(5) ++ "Close\x00" ++ "\x00\x00" ++
        "\x06\x01s\x00" ++ little_endian(30) ++ "org.freedesktop.portal.Desktop\x00" ++ "\x00";

    var storage: [1024]u8 = undefined;

    const actual = try serialize(&storage, close_message(5, handle_sample), &.{});

    try testing.expectEqualSlices(u8, expected, actual);
}

test "a captured Response signal yields the chosen file's path" {
    var bytes: [@divExact(captured_response_hex.len, 2)]u8 = undefined;

    _ = try std.fmt.hexToBytes(&bytes, captured_response_hex);

    const message = try message_of(&bytes);

    try testing.expectEqual(wire.Kind.signal, message.header.kind);
    try testing.expectEqualStrings(":1.75", message.header.sender);
    try testing.expectEqualStrings(handle_sample, message.header.path);
    try testing.expectEqualStrings(request_interface, message.header.interface);
    try testing.expectEqualStrings(response_member, message.header.member);

    const response = try parse_response(&message);

    try testing.expectEqualStrings(
        "file:///tmp/My%20Pictures/caf%C3%A9%231.png",
        response.chosen,
    );

    var buffer: [interface.path_bytes_max]u8 = undefined;

    const path = try decode_file_uri(response.chosen, &buffer);

    try testing.expectEqualStrings("/tmp/My Pictures/caf\xC3\xA9#1.png", path);
}

test "a response code maps to chosen, cancelled, or failed" {
    const uri = "file:///tmp/a%20b";

    const chosen = little_endian(0) ++ little_endian(42) ++
        little_endian(4) ++ "uris\x00" ++ "\x02as\x00" ++ "\x00\x00\x00" ++
        little_endian(22) ++ little_endian(uri.len) ++ uri ++ "\x00";

    const cancelled = little_endian(1) ++ little_endian(0);
    const failed = little_endian(2) ++ little_endian(0);
    const unknown = little_endian(7) ++ little_endian(0);
    const empty = little_endian(0) ++ little_endian(0);
    const trailing = chosen ++ "\x00";
    const truncated = chosen[0 .. chosen.len - 3];

    try testing.expectEqualStrings(uri, (try parse_response(&signal_of(chosen))).chosen);
    try testing.expectEqual(Response.cancelled, try parse_response(&signal_of(&cancelled)));
    try testing.expectEqual(Response.failed, try parse_response(&signal_of(&failed)));
    try testing.expectEqual(Response.failed, try parse_response(&signal_of(&unknown)));
    try testing.expectError(error.Malformed, parse_response(&signal_of(&empty)));
    try testing.expectError(error.Malformed, parse_response(&signal_of(trailing)));
    try testing.expectError(error.Truncated, parse_response(&signal_of(truncated)));
}

test "a nested variant in the results is skipped by its own signature" {
    const uri = "file:///x";

    const body = little_endian(0) ++ little_endian(74) ++
        little_endian(5) ++ "outer\x00" ++ "\x01v\x00" ++ "\x05(svy)\x00" ++ "\x00\x00\x00\x00" ++
        little_endian(1) ++ "k\x00" ++ "\x01y\x00" ++ "\x09" ++ "\x07" ++
        "\x00\x00\x00\x00\x00" ++
        little_endian(4) ++ "uris\x00" ++ "\x02as\x00" ++ "\x00\x00\x00" ++
        little_endian(14) ++ little_endian(uri.len) ++ uri ++ "\x00";

    try testing.expectEqualStrings(uri, (try parse_response(&signal_of(body))).chosen);
}

test "request_path follows the portal's rule for the sender's unique name" {
    var buffer: [handle_bytes_max]u8 = undefined;

    try testing.expectEqualStrings(handle_sample, request_path(&buffer, ":1.42").?);
    try testing.expect(request_path(&buffer, "1.42") == null);
    try testing.expect(request_path(&buffer, ":") == null);
    try testing.expect(request_path(&buffer, ":1.4-2") == null);

    const longest: [Client.name_bytes_max]u8 = @splat('7');
    var name = longest;

    name[0] = ':';

    try testing.expect(is_handle(request_path(&buffer, &name).?));
}

test "is_handle accepts exactly the D-Bus object paths that fit" {
    const too_long: [handle_bytes_max + 1]u8 = @splat('a');

    try testing.expect(is_handle("/"));
    try testing.expect(is_handle(handle_sample));
    try testing.expect(!is_handle(""));
    try testing.expect(!is_handle("org/x"));
    try testing.expect(!is_handle("/a//b"));
    try testing.expect(!is_handle("/a/"));
    try testing.expect(!is_handle("/a'b"));
    try testing.expect(!is_handle(&too_long));
}

test "decode_file_uri agrees with GLib on a table of file URIs" {
    const Case = struct {
        expected: []const u8,
        uri: []const u8,
    };

    const accepted = [_]Case{
        .{
            .expected = "/tmp/My Pictures/caf\xC3\xA9#1?.png",
            .uri = "file:///tmp/My%20Pictures/caf%C3%A9%231%3F.png",
        },
        .{
            .expected = "/tmp/a%b/~x!$&'()*+,;=:@-_.png",
            .uri = "file:///tmp/a%25b/~x!$&'()*+,%3B=:@-_.png",
        },
        .{ .expected = "/tmp/x", .uri = "file://localhost/tmp/x" },
        .{ .expected = "/tmp/x", .uri = "FILE://LocalHost/tmp/x" },
        .{ .expected = "/tmp/x", .uri = "file:/tmp/x" },
        .{ .expected = "/", .uri = "file:///" },
    };

    var buffer: [interface.path_bytes_max]u8 = undefined;

    for (accepted) |case| {
        try testing.expectEqualStrings(case.expected, try decode_file_uri(case.uri, &buffer));
    }

    const invalid = [_][]const u8{
        "file:///tmp/a%2Fb",
        "file:///tmp/a%00b",
        "file:///tmp/a%zz",
        "file:///tmp/a%4",
        "file:///tmp/a#fragment",
        "file:///tmp/a?query",
        "file:tmp/x",
        "file://host",
    };

    for (invalid) |uri| {
        try testing.expectError(error.UriInvalid, decode_file_uri(uri, &buffer));
    }

    try testing.expectError(error.UriUnsupported, decode_file_uri("smb://server/share/x", &buffer));
    try testing.expectError(error.UriUnsupported, decode_file_uri("file://server/x", &buffer));
    try testing.expectError(error.UriUnsupported, decode_file_uri("file", &buffer));
    try testing.expectError(error.PathTooLong, decode_file_uri("file:///abcd", buffer[0..4]));
    try testing.expectEqualStrings("/abc", try decode_file_uri("file:///abc", buffer[0..4]));
}

test "decode_file_uri inverts the path encoding of std.Uri" {
    var prng = std.Random.DefaultPrng.init(0x706f7274616c);
    const random = prng.random();

    var round: u32 = 0;

    while (round < 512) : (round += 1) {
        var raw_storage: [64]u8 = undefined;
        var encoded_storage: [3 * 64 + 16]u8 = undefined;
        var decoded_storage: [64]u8 = undefined;
        var standard_storage: [64]u8 = undefined;

        const length = 1 + random.uintLessThan(usize, raw_storage.len);
        const raw = raw_storage[0..length];

        random.bytes(raw);
        raw[0] = '/';

        for (raw) |*byte| {
            if (byte.* == 0) byte.* = '/';
        }

        var writer: std.Io.Writer = .fixed(&encoded_storage);

        try writer.writeAll("file://");
        try std.Uri.Component.formatPath(.{ .raw = raw }, &writer);

        const uri = writer.buffered();
        const decoded = try decode_file_uri(uri, &decoded_storage);
        const parsed = try std.Uri.parse(uri);
        const standard = try parsed.path.toRaw(&standard_storage);

        try testing.expectEqualSlices(u8, raw, decoded);
        try testing.expectEqualSlices(u8, standard, decoded);
    }
}

test "a request is refused with the error that names the field at fault" {
    const long_title: [title_bytes_max + 1]u8 = @splat('t');
    const long_parent: [parent_bytes_max + 1]u8 = @splat('p');
    const long_name: [filter_name_bytes_max + 1]u8 = @splat('n');
    const long_type: [mime_type_bytes_max + 1]u8 = @splat('m');
    const types: [mime_type_count_max + 1][]const u8 = @splat("image/png");
    const filter: Filter = .{ .mime_types = &.{"image/png"}, .name = "Images" };
    const filters: [filter_count_max + 1]Filter = @splat(filter);

    try request_sample.validate();

    try testing.expectError(error.TitleTooLong, (Request{ .title = &long_title }).validate());
    try testing.expectError(error.TitleInvalid, (Request{ .title = "\xC3\x28" }).validate());

    const parented: Request = .{ .parent = &long_parent, .title = "t" };
    const broken: Request = .{ .parent = "x11:\x00", .title = "t" };
    const crowded: Request = .{ .filters = &filters, .title = "t" };
    const folder: Request = .{ .directory = true, .title = "t" };
    const filtered: Request = .{ .directory = true, .filters = filters[0..1], .title = "t" };

    try testing.expectError(error.ParentTooLong, parented.validate());
    try testing.expectError(error.ParentInvalid, broken.validate());
    try testing.expectError(error.FiltersExhausted, crowded.validate());
    try folder.validate();
    try testing.expectError(error.DirectoryFiltered, filtered.validate());

    const unnamed: Filter = .{ .mime_types = &.{"image/png"}, .name = "" };
    const verbose: Filter = .{ .mime_types = &.{"image/png"}, .name = &long_name };
    const garbled: Filter = .{ .mime_types = &.{"image/png"}, .name = "\xFF" };
    const untyped: Filter = .{ .mime_types = &.{}, .name = "Images" };
    const overtyped: Filter = .{ .mime_types = &types, .name = "Images" };
    const blank: Filter = .{ .mime_types = &.{""}, .name = "Images" };
    const wide: Filter = .{ .mime_types = &.{&long_type}, .name = "Images" };
    const terminated: Filter = .{ .mime_types = &.{"image/\x00png"}, .name = "Images" };

    try testing.expectError(error.NameEmpty, unnamed.validate());
    try testing.expectError(error.NameTooLong, verbose.validate());
    try testing.expectError(error.NameInvalid, garbled.validate());
    try testing.expectError(error.MimeTypesEmpty, untyped.validate());
    try testing.expectError(error.MimeTypesExhausted, overtyped.validate());
    try testing.expectError(error.MimeTypeEmpty, blank.validate());
    try testing.expectError(error.MimeTypeTooLong, wide.validate());
    try testing.expectError(error.MimeTypeInvalid, terminated.validate());
}

test "a request at every bound fits the OpenFile body" {
    const title: [title_bytes_max]u8 = @splat('t');
    const parent: [parent_bytes_max]u8 = @splat('p');
    const name: [filter_name_bytes_max]u8 = @splat('n');
    const mime_type: [mime_type_bytes_max]u8 = @splat('m');
    const types: [mime_type_count_max][]const u8 = @splat(&mime_type);
    const filter: Filter = .{ .mime_types = &types, .name = &name };
    const filters: [filter_count_max]Filter = @splat(filter);
    const request: Request = .{ .filters = &filters, .parent = &parent, .title = &title };

    try request.validate();

    var storage: [body_bytes_max]u8 = undefined;
    var writer = wire.Writer.init(&storage);

    try write_open_file(&writer, &request);

    try testing.expect(writer.length <= body_bytes_max);
}
