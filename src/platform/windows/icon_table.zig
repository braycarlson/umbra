const std = @import("std");

const w32 = @import("win32.zig");

const interface = @import("../interface.zig");

const assert = std.debug.assert;

const CapacityError = interface.CapacityError;
const Handle = interface.Icon;
const PlatformError = interface.PlatformError;
const Source = interface.Icon.Source;

const icon_count_max = interface.icon_count_max;
const path_bytes_max = interface.path_bytes_max;
const pixmap_dimension_max = interface.pixmap_dimension_max;

const IconTable = @This();

entries: [icon_count_max]?NativeIcon,

const NativeError = error{
    CreateFailed,
    LoadFailed,
    PathConversionFailed,
    PathTooLong,
};

const resource_application: u32 = 32512;
const resource_error: u32 = 32513;
const resource_question: u32 = 32514;
const resource_warning: u32 = 32515;
const resource_information: u32 = 32516;
const resource_shield: u32 = 32518;
const small_width_default: u32 = 16;

comptime {
    assert(icon_count_max > 0);
    assert(path_bytes_max > 0);
    assert(small_width_default <= pixmap_dimension_max);
}

pub const System = enum(u8) {
    application = 0,
    err = 1,
    information = 2,
    question = 3,
    shield = 4,
    warning = 5,

    pub fn from_stock(stock: interface.Icon.Stock) System {
        const result = switch (stock) {
            .application => System.application,
            .err => System.err,
            .information => System.information,
            .question => System.question,
            .shield => System.shield,
            .warning => System.warning,
        };

        return result;
    }

    pub fn to_resource(system: System) [*:0]align(1) const u16 {
        const id: u32 = switch (system) {
            .application => resource_application,
            .err => resource_error,
            .information => resource_information,
            .question => resource_question,
            .shield => resource_shield,
            .warning => resource_warning,
        };

        const result: [*:0]align(1) const u16 = @ptrFromInt(id);
        return result;
    }
};

pub const NativeSource = union(enum) {
    file: File,
    system: System,

    pub const File = struct {
        path: []const u8,
    };
};

pub const LoadOptions = struct {
    default_size: bool = true,
    height: u32 = 0,
    shared: bool = false,
    source: NativeSource,
    width: u32 = 0,
};

pub const NativeIcon = struct {
    handle: w32.HICON,
    owned: bool = true,

    pub fn load(options: LoadOptions) NativeError!NativeIcon {
        if (options.source == .file) assert(options.source.file.path.len > 0);

        const result = switch (options.source) {
            .file => |source| load_from_file(source, options),
            .system => |system| load_from_system(system),
        };

        return result;
    }

    pub fn deinit(icon: *const NativeIcon) bool {
        if (!icon.owned) return true;
        if (!icon.is_valid()) return true;
        return w32.DestroyIcon(icon.handle) != 0;
    }

    pub fn is_valid(icon: *const NativeIcon) bool {
        return @intFromPtr(icon.handle) != 0;
    }
};

pub fn init(table: *IconTable) void {
    table.entries = @splat(null);

    assert(table.live_count() == 0);
    assert(table.entries[0] == null);
}

pub fn load(table: *IconTable, source: Source) (CapacityError || PlatformError)!Handle {
    assert(source.is_valid());

    const slot = table.find_empty_slot() orelse return error.IconsExhausted;

    assert(slot < icon_count_max);

    const icon = load_native(source) catch {
        return error.IconLoadFailed;
    };

    table.entries[slot] = icon;

    assert(table.entries[slot] != null);

    return @fromBackingInt(slot);
}

pub fn destroy(table: *IconTable, handle: Handle) void {
    assert(@backingInt(handle) < icon_count_max);

    const slot = @backingInt(handle);
    const icon = table.entries[slot] orelse return;

    _ = icon.deinit();

    table.entries[slot] = null;

    assert(table.entries[slot] == null);
}

pub fn get(table: *const IconTable, handle: Handle) ?NativeIcon {
    assert(@backingInt(handle) < icon_count_max);

    return table.entries[@backingInt(handle)];
}

pub fn live_count(table: *const IconTable) u32 {
    var total: u32 = 0;
    var index: u32 = 0;

    while (index < icon_count_max) : (index += 1) {
        assert(index < icon_count_max);

        if (table.entries[index] != null) total += 1;
    }

    assert(total <= icon_count_max);

    return total;
}

fn load_native(source: Source) NativeError!NativeIcon {
    assert(source.is_valid());

    const result = switch (source) {
        .file_path => |path| try NativeIcon.load(.{ .source = .{ .file = .{ .path = path } } }),
        .pixels => |pixmap| try load_from_pixels(pixmap),
        .pixmaps => |pixmaps| blk: {
            const pixmap = interface.pixmap_nearest(pixmaps, small_width());

            break :blk try load_from_pixels(pixmap.*);
        },
        .stock => |stock| try NativeIcon.load(.{
            .source = .{ .system = System.from_stock(stock) },
        }),
    };

    return result;
}

fn small_width() u32 {
    const metric = w32.GetSystemMetrics(w32.SM_CXSMICON);
    if (metric <= 0) return small_width_default;

    const result = @min(@as(u32, @intCast(metric)), pixmap_dimension_max);

    assert(result > 0);

    return result;
}

fn find_empty_slot(table: *const IconTable) ?u32 {
    var index: u32 = 0;

    while (index < icon_count_max) : (index += 1) {
        assert(index < icon_count_max);

        if (table.entries[index] == null) return index;
    }

    return null;
}

fn load_from_file(source: NativeSource.File, options: LoadOptions) NativeError!NativeIcon {
    assert(source.path.len > 0);
    assert(options.source == .file);

    if (source.path.len == 0) return NativeError.PathTooLong;
    if (source.path.len >= path_bytes_max) return NativeError.PathTooLong;

    var wide: [path_bytes_max]u16 = undefined;

    const length = std.unicode.utf8ToUtf16Le(wide[0..source.path.len], source.path) catch {
        return NativeError.PathConversionFailed;
    };

    assert(length > 0);
    assert(length < path_bytes_max);

    wide[length] = 0;

    var flags: u32 = w32.LR_LOADFROMFILE;

    if (options.default_size) flags |= w32.LR_DEFAULTSIZE;
    if (options.shared) flags |= w32.LR_SHARED;

    const handle: ?w32.HICON = @ptrCast(w32.LoadImageW(
        null,
        @ptrCast(&wide),
        w32.IMAGE_ICON,
        @intCast(options.width),
        @intCast(options.height),
        flags,
    ));

    if (handle == null) {
        return NativeError.LoadFailed;
    }

    assert(handle != null);

    const result = NativeIcon{ .handle = handle.?, .owned = !options.shared };

    return result;
}

fn load_from_pixels(pixmap: interface.Icon.Pixmap) NativeError!NativeIcon {
    assert(pixmap.is_valid());

    const width: i32 = @intCast(pixmap.width);
    const height: i32 = @intCast(pixmap.height);

    var header = std.mem.zeroes(w32.BITMAPINFO);

    header.bmiHeader.biSize = @sizeOf(w32.BITMAPINFOHEADER);
    header.bmiHeader.biWidth = width;
    header.bmiHeader.biHeight = -height;
    header.bmiHeader.biPlanes = 1;
    header.bmiHeader.biBitCount = 32;
    header.bmiHeader.biCompression = w32.BI_RGB;

    var bits: ?*anyopaque = null;

    const color = w32.CreateDIBSection(null, &header, w32.DIB_RGB_COLORS, &bits, null, 0);

    if (color == null) {
        return NativeError.CreateFailed;
    }

    defer _ = w32.DeleteObject(color.?);

    if (bits == null) {
        return NativeError.CreateFailed;
    }

    copy_argb_to_bgra(@ptrCast(bits.?), pixmap);

    const mask = w32.CreateBitmap(width, height, 1, 1, null);

    if (mask == null) {
        return NativeError.CreateFailed;
    }

    defer _ = w32.DeleteObject(mask.?);

    var info = std.mem.zeroes(w32.ICONINFO);

    info.fIcon = 1;
    info.hbmColor = color.?;
    info.hbmMask = mask.?;

    const handle = w32.CreateIconIndirect(&info);

    if (handle == null) {
        return NativeError.CreateFailed;
    }

    const result = NativeIcon{ .handle = handle.?, .owned = true };

    return result;
}

fn copy_argb_to_bgra(destination: [*]u8, pixmap: interface.Icon.Pixmap) void {
    assert(@intFromPtr(destination) >= @intFromPtr(pixmap.argb.ptr) + pixmap.argb.len or
        @intFromPtr(pixmap.argb.ptr) >= @intFromPtr(destination) + pixmap.argb.len);
    assert(pixmap.is_valid());
    assert(pixmap.argb.len <= interface.pixmap_bytes_max);

    const count = pixmap.argb.len;

    var index: u64 = 0;

    while (index + interface.channel_count <= count) : (index += interface.channel_count) {
        assert(index + 3 < count);

        destination[index + 0] = pixmap.argb[index + 3];
        destination[index + 1] = pixmap.argb[index + 2];
        destination[index + 2] = pixmap.argb[index + 1];
        destination[index + 3] = pixmap.argb[index + 0];
    }

    assert(index == count);
}

fn load_from_system(system: System) NativeError!NativeIcon {
    const handle = w32.LoadIconW(null, system.to_resource());

    if (handle == null) {
        return NativeError.LoadFailed;
    }

    assert(handle != null);

    const result = NativeIcon{ .handle = handle.?, .owned = false };

    return result;
}

const testing = std.testing;

test "a system icon maps to a valid resource pointer" {
    const app_resource = System.application.to_resource();
    const shield_resource = System.shield.to_resource();

    try testing.expect(@intFromPtr(app_resource) != 0);
    try testing.expect(@intFromPtr(shield_resource) != 0);
    try testing.expect(@intFromPtr(app_resource) != @intFromPtr(shield_resource));
}

test "every stock icon maps to a system icon" {
    try testing.expectEqual(System.application, System.from_stock(.application));
    try testing.expectEqual(System.err, System.from_stock(.err));
    try testing.expectEqual(System.information, System.from_stock(.information));
    try testing.expectEqual(System.question, System.from_stock(.question));
    try testing.expectEqual(System.shield, System.from_stock(.shield));
    try testing.expectEqual(System.warning, System.from_stock(.warning));
}

test "an icon with a handle is valid" {
    const icon = NativeIcon{ .handle = @ptrFromInt(0x12345678), .owned = true };

    try testing.expect(icon.is_valid());
}

test "tearing down an unowned icon leaves the handle alone" {
    const icon = NativeIcon{ .handle = @ptrFromInt(0x12345678), .owned = false };
    const result = icon.deinit();

    try testing.expect(result);
}

test "a file source carries its path" {
    const src = NativeSource{ .file = .{ .path = "test.ico" } };

    switch (src) {
        .file => |source| {
            try testing.expectEqualStrings("test.ico", source.path);
        },
        else => try testing.expect(false),
    }
}

test "LoadOptions defaults" {
    const options = LoadOptions{ .source = .{ .system = .application } };

    try testing.expect(options.default_size);
    try testing.expect(!options.shared);
    try testing.expectEqual(@as(u32, 0), options.width);
    try testing.expectEqual(@as(u32, 0), options.height);
}

test "the small icon width is one a pixmap can have" {
    const width = small_width();

    try testing.expect(width > 0);
    try testing.expect(width <= pixmap_dimension_max);
}

test "an icon of several pixmaps loads as one native icon" {
    var table: IconTable = undefined;

    table.init();

    const argb: [32 * 32 * interface.channel_count]u8 = @splat(0xFF);

    const handle = try table.load(.{ .pixmaps = &.{
        interface.Icon.Pixmap.init(argb[0 .. 16 * 16 * interface.channel_count], 16, 16),
        interface.Icon.Pixmap.init(&argb, 32, 32),
    } });

    try testing.expect(table.get(handle).?.is_valid());
    try testing.expectEqual(@as(u32, 1), table.live_count());

    table.destroy(handle);

    try testing.expectEqual(@as(u32, 0), table.live_count());
}

test "a stock icon loads into the table and frees its slot" {
    var table: IconTable = undefined;

    table.init();

    const handle = try table.load(.{ .stock = .information });

    try testing.expect(table.get(handle) != null);
    try testing.expectEqual(@as(u32, 1), table.live_count());

    table.destroy(handle);

    try testing.expectEqual(@as(u32, 0), table.live_count());
}
