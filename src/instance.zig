const std = @import("std");

const platform = @import("platform.zig");

const assert = std.debug.assert;

const Dir = std.Io.Dir;
const File = std.Io.File;

pub const Instance = struct {
    directory: [directory_bytes_max]u8,
    directory_length: u32,
    lock: ?File,

    pub const ClaimError = Dir.CreateDirPathError || File.OpenError || File.LockError;
    pub const InitError = error{NameTooLong};
    pub const RequestError = Dir.CreateDirPathError || Dir.WriteFileError || Dir.RenameError;
    pub const TakeError = Dir.DeleteFileError || Dir.ReadFileError || Dir.RenameError;

    pub const Token = struct {
        bytes: [token_bytes_max]u8,
        length: u32,

        pub fn slice(token: *const Token) []const u8 {
            assert(token.length <= token_bytes_max);

            return token.bytes[0..token.length];
        }
    };

    pub const directory_bytes_max: u32 = platform.path_bytes_max - longest_name.len - 1;
    pub const token_bytes_max: u32 = platform.activation_token_bytes_max;

    pub fn init(instance: *Instance, directory: []const u8) InitError!void {
        assert(directory.len > 0);

        if (directory.len > directory_bytes_max) return error.NameTooLong;

        @memcpy(instance.directory[0..directory.len], directory);

        instance.directory_length = @intCast(directory.len);
        instance.lock = null;

        assert(instance.lock == null);
        assert(std.mem.eql(u8, instance.directory_slice(), directory));
    }

    pub fn claim(instance: *Instance, io: std.Io) ClaimError!bool {
        assert(instance.lock == null);
        assert(instance.directory_length > 0);

        try Dir.cwd().createDirPath(io, instance.directory_slice());

        var buffer: [platform.path_bytes_max]u8 = undefined;

        const path = instance.join(&buffer, lock_name);
        const file = try Dir.cwd().createFile(io, path, .{ .truncate = false });

        const locked = file.tryLock(io, .exclusive) catch |err| {
            file.close(io);

            return err;
        };

        if (!locked) {
            file.close(io);

            return false;
        }

        instance.lock = file;

        assert(instance.lock != null);

        return true;
    }

    pub fn release(instance: *Instance, io: std.Io) void {
        const file = instance.lock orelse return;

        file.close(io);

        instance.lock = null;

        assert(instance.lock == null);
    }

    pub fn request(instance: *const Instance, io: std.Io, token: []const u8) RequestError!void {
        assert(token.len <= token_bytes_max);
        assert(instance.directory_length > 0);

        var part_buffer: [platform.path_bytes_max]u8 = undefined;
        var request_buffer: [platform.path_bytes_max]u8 = undefined;

        const part = instance.join(&part_buffer, part_name);
        const target = instance.join(&request_buffer, request_name);

        try Dir.cwd().createDirPath(io, instance.directory_slice());
        try Dir.cwd().writeFile(io, .{ .sub_path = part, .data = token });
        try Dir.rename(Dir.cwd(), part, Dir.cwd(), target, io);
    }

    pub fn request_path(
        instance: *const Instance,
        buffer: *[platform.path_bytes_max]u8,
    ) []const u8 {
        assert(instance.directory_length > 0);

        const result = instance.join(buffer, request_name);

        assert(std.mem.endsWith(u8, result, request_name));

        return result;
    }

    pub fn take(instance: *const Instance, io: std.Io, token: *Token) TakeError!bool {
        assert(instance.directory_length > 0);

        var request_buffer: [platform.path_bytes_max]u8 = undefined;
        var taken_buffer: [platform.path_bytes_max]u8 = undefined;

        const target = instance.join(&request_buffer, request_name);
        const taken = instance.join(&taken_buffer, taken_name);

        Dir.rename(Dir.cwd(), target, Dir.cwd(), taken, io) catch |err| switch (err) {
            error.FileNotFound => return false,
            else => return err,
        };

        var buffer: [token_bytes_max + 1]u8 = undefined;

        const content = try Dir.cwd().readFile(io, taken, &buffer);
        const fits = content.len <= token_bytes_max;
        const length: u32 = if (fits) @intCast(content.len) else 0;

        @memcpy(token.bytes[0..length], content[0..length]);

        token.length = length;

        try Dir.cwd().deleteFile(io, taken);

        assert(token.length <= token_bytes_max);

        return true;
    }

    fn directory_slice(instance: *const Instance) []const u8 {
        assert(instance.directory_length > 0);
        assert(instance.directory_length <= directory_bytes_max);

        return instance.directory[0..instance.directory_length];
    }

    fn join(
        instance: *const Instance,
        buffer: *[platform.path_bytes_max]u8,
        comptime name: []const u8,
    ) []const u8 {
        comptime assert(name.len <= longest_name.len);

        const directory = instance.directory_slice();
        const length = directory.len + 1 + name.len;

        assert(length <= buffer.len);

        @memcpy(buffer[0..directory.len], directory);

        buffer[directory.len] = '/';

        @memcpy(buffer[directory.len + 1 .. length], name);

        return buffer[0..length];
    }
};

const lock_name = "instance.lock";
const longest_name = taken_name;
const part_name = "activate.part";
const request_name = "activate";
const taken_name = "activate.taken";

comptime {
    assert(lock_name.len <= longest_name.len);
    assert(part_name.len <= longest_name.len);
    assert(request_name.len <= longest_name.len);
    assert(Instance.directory_bytes_max > 0);
}

const testing = std.testing;

const temporary_options: Dir.OpenOptions = .{
    .access_sub_paths = true,
    .follow_symlinks = true,
    .iterate = false,
};

fn test_directory(temporary: *testing.TmpDir, buffer: *[platform.path_bytes_max]u8) ![]const u8 {
    const length = try temporary.dir.realPath(testing.io, buffer);

    assert(length > 0);

    return std.mem.print(buffer[length..], "{s}/example", .{buffer[0..length]});
}

test Instance {
    const io = testing.io;

    var temporary = testing.tmpDir(temporary_options);
    defer temporary.cleanup();

    var buffer: [platform.path_bytes_max]u8 = undefined;
    var primary: Instance = undefined;

    try primary.init(try test_directory(&temporary, &buffer));
    defer primary.release(io);

    try testing.expect(try primary.claim(io));

    var second: Instance = undefined;

    try second.init(primary.directory_slice());

    try testing.expect(!try second.claim(io));

    try second.request(io, "gnome-shell/Example/2541-0-fedora_TIME51234");

    var token: Instance.Token = undefined;

    const taken = try primary.take(io, &token);

    try testing.expect(taken);
    try testing.expectEqualStrings("gnome-shell/Example/2541-0-fedora_TIME51234", token.slice());

    const taken_again = try primary.take(io, &token);

    try testing.expect(!taken_again);
}

test "a released instance lets the next one claim, and an empty request still counts" {
    const io = testing.io;

    var temporary = testing.tmpDir(temporary_options);
    defer temporary.cleanup();

    var buffer: [platform.path_bytes_max]u8 = undefined;
    var first: Instance = undefined;
    var second: Instance = undefined;

    try first.init(try test_directory(&temporary, &buffer));
    try second.init(first.directory_slice());

    try testing.expect(try first.claim(io));

    first.release(io);

    try testing.expect(try second.claim(io));

    second.release(io);

    var token: Instance.Token = undefined;

    const taken_early = try first.take(io, &token);

    try testing.expect(!taken_early);

    try first.request(io, "");

    const taken = try second.take(io, &token);

    try testing.expect(taken);
    try testing.expectEqual(@as(u32, 0), token.length);
}

test "a directory too long for the request names is refused" {
    var instance: Instance = undefined;

    const long: [Instance.directory_bytes_max + 1]u8 = @splat('d');

    try testing.expectError(error.NameTooLong, instance.init(&long));
}
