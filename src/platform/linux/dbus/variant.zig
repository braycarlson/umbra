const std = @import("std");

const interface = @import("../../interface.zig");
const wire = @import("wire.zig");

const assert = std.debug.assert;

pub const Error = wire.Error;

pub const Writer = wire.Writer;

pub fn put_string(writer: *Writer, value: []const u8) Error!void {
    assert(value.len <= wire.string_bytes_max);

    try writer.put_signature("s");
    try writer.put_string(value);
}

pub fn put_object(writer: *Writer, value: []const u8) Error!void {
    assert(value.len > 0);
    assert(value[0] == '/');

    try writer.put_signature("o");
    try writer.put_string(value);
}

pub fn put_bool(writer: *Writer, value: bool) Error!void {
    try writer.put_signature("b");
    try writer.put_bool(value);
}

pub fn put_u32(writer: *Writer, value: u32) Error!void {
    try writer.put_signature("u");
    try writer.put_u32(value);
}

pub fn put_i32(writer: *Writer, value: i32) Error!void {
    try writer.put_signature("i");
    try writer.put_i32(value);
}

pub fn put_dict_entry_string(writer: *Writer, key: []const u8, value: []const u8) Error!void {
    assert(key.len > 0);
    assert(value.len <= wire.string_bytes_max);

    try writer.pad_to(wire.align_of(wire.code_dict_entry));
    try writer.put_string(key);
    try put_string(writer, value);
}

pub fn put_dict_entry_bool(writer: *Writer, key: []const u8, value: bool) Error!void {
    assert(key.len > 0);

    try writer.pad_to(wire.align_of(wire.code_dict_entry));
    try writer.put_string(key);
    try put_bool(writer, value);
}

pub fn put_dict_entry_i32(writer: *Writer, key: []const u8, value: i32) Error!void {
    assert(key.len > 0);

    try writer.pad_to(wire.align_of(wire.code_dict_entry));
    try writer.put_string(key);
    try put_i32(writer, value);
}

pub fn put_empty_array(writer: *Writer, element_alignment: u32) Error!void {
    assert(element_alignment == 1 or element_alignment == 2 or
        element_alignment == 4 or element_alignment == 8);

    const marker = try writer.open_array(element_alignment);

    try writer.close_array(marker);
}

pub fn put_pixmap_array(writer: *Writer, pixmaps: []const interface.Icon.Pixmap) Error!void {
    assert(pixmaps.len <= interface.pixmap_count_max);

    const outer = try writer.open_array(wire.align_of(wire.code_struct));

    for (pixmaps) |*pixmap| {
        assert(pixmap.is_valid());

        try writer.pad_to(wire.align_of(wire.code_struct));
        try writer.put_i32(@intCast(pixmap.width));
        try writer.put_i32(@intCast(pixmap.height));

        const inner = try writer.open_array(wire.align_of(wire.code_byte));

        try writer.put_slice(pixmap.argb);
        try writer.close_array(inner);
    }

    try writer.close_array(outer);
}

const testing = std.testing;

test "put_string writes a signature and a value" {
    var storage: [64]u8 = undefined;
    var writer = Writer.init(&storage);

    try put_string(&writer, "umbra");

    var reader = wire.Reader.init(writer.bytes());

    try testing.expectEqualStrings("s", try reader.take_signature());
    try testing.expectEqualStrings("umbra", try reader.take_string());
}

test "put_bool writes a four byte boolean" {
    var storage: [64]u8 = undefined;
    var writer = Writer.init(&storage);

    try put_bool(&writer, true);

    var reader = wire.Reader.init(writer.bytes());

    try testing.expectEqualStrings("b", try reader.take_signature());
    try testing.expectEqual(@as(u32, 1), try reader.take_u32());
}

test "put_empty_array writes a zero length" {
    var storage: [64]u8 = undefined;
    var writer = Writer.init(&storage);

    try put_empty_array(&writer, 8);

    var reader = wire.Reader.init(writer.bytes());

    try testing.expectEqual(@as(u32, 0), try reader.take_u32());
}

test "put_pixmap_array writes the dimensions and the payload" {
    var storage: [128]u8 = undefined;
    var writer = Writer.init(&storage);

    const argb = [_]u8{ 1, 2, 3, 4 };

    try put_pixmap_array(&writer, &.{interface.Icon.Pixmap.init(&argb, 1, 1)});

    var reader = wire.Reader.init(writer.bytes());

    const outer = try reader.take_u32();

    try testing.expect(outer > 0);
    try reader.skip_to(8);
    try testing.expectEqual(@as(i32, 1), try reader.take_i32());
    try testing.expectEqual(@as(i32, 1), try reader.take_i32());
    try testing.expectEqual(@as(u32, 4), try reader.take_u32());
}

test "put_pixmap_array aligns each pixmap after the first" {
    var storage: [128]u8 = undefined;
    var writer = Writer.init(&storage);

    const argb = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12 };

    const pixmaps = [_]interface.Icon.Pixmap{
        interface.Icon.Pixmap.init(argb[0..4], 1, 1),
        interface.Icon.Pixmap.init(argb[4..12], 2, 1),
    };

    try put_pixmap_array(&writer, &pixmaps);

    var reader = wire.Reader.init(writer.bytes());

    const length = try reader.take_u32();

    try reader.skip_to(8);

    const start = reader.offset;

    for (pixmaps) |pixmap| {
        try reader.skip_to(8);
        try testing.expectEqual(pixmap.width, @as(u32, @intCast(try reader.take_i32())));
        try testing.expectEqual(pixmap.height, @as(u32, @intCast(try reader.take_i32())));
        try testing.expectEqual(pixmap.argb.len, try reader.take_u32());

        for (pixmap.argb) |byte| {
            try testing.expectEqual(byte, try reader.take_byte());
        }
    }

    try testing.expectEqual(length, reader.offset - start);
    try testing.expectEqual(@as(u32, 0), reader.remaining());
}

test "put_pixmap_array writes an empty outer array without pixels" {
    var storage: [64]u8 = undefined;
    var writer = Writer.init(&storage);

    try put_pixmap_array(&writer, &.{});

    var reader = wire.Reader.init(writer.bytes());

    try testing.expectEqual(@as(u32, 0), try reader.take_u32());
}

test "put_dict_entry_string writes a keyed variant" {
    var storage: [128]u8 = undefined;
    var writer = Writer.init(&storage);

    try put_dict_entry_string(&writer, "label", "Quit");

    var reader = wire.Reader.init(writer.bytes());

    try testing.expectEqualStrings("label", try reader.take_string());
    try testing.expectEqualStrings("s", try reader.take_signature());
    try testing.expectEqualStrings("Quit", try reader.take_string());
}
