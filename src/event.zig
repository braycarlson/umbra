const std = @import("std");

const platform = @import("platform.zig");

const assert = std.debug.assert;

pub const Event = struct {
    payload: Payload,
    timestamp_ms: u64,

    pub const Kind = enum(u8) {
        app_init = 0,
        app_shutdown = 1,
        custom = 2,
        menu_select = 3,
        menu_show = 4,
        quit_request = 5,
        taskbar_restart = 6,
        timer_tick = 7,
        tray_double_click = 8,
        tray_left_click = 9,
        tray_right_click = 10,

        pub fn is_valid(tag: Kind) bool {
            return @backingInt(tag) < kind_count;
        }
    };

    pub const Payload = union(Kind) {
        app_init: void,
        app_shutdown: void,
        custom: Custom,
        menu_select: Selection,
        menu_show: void,
        quit_request: void,
        taskbar_restart: void,
        timer_tick: Tick,
        tray_double_click: void,
        tray_left_click: void,
        tray_right_click: void,
    };

    pub const Code = enum(u32) { _ };

    pub const Custom = struct {
        code: Code,
    };

    pub const Selection = struct {
        checked: bool,
        id: u32,
    };

    pub const Tick = struct {
        id: u32,
        count: u64,
    };

    pub const timestamp_ms_max: u64 = 1 << 53;

    pub fn create(payload: Payload, timestamp_ms: u64) Event {
        assert(timestamp_ms <= timestamp_ms_max);

        const result = Event{ .payload = payload, .timestamp_ms = timestamp_ms };

        assert(result.kind().is_valid());

        return result;
    }

    pub fn kind(event: *const Event) Kind {
        const result = std.meta.activeTag(event.payload);

        assert(result.is_valid());

        return result;
    }
};

pub const kind_count: u8 = @typeInfo(Event.Kind).@"enum".field_names.len;

comptime {
    assert(kind_count == 11);
}

const testing = std.testing;

test Event {
    const selected = Event.create(.{ .menu_select = .{ .checked = true, .id = 7 } }, 1_000);

    try testing.expectEqual(Event.Kind.menu_select, selected.kind());
    try testing.expectEqual(@as(u32, 7), selected.payload.menu_select.id);
    try testing.expect(selected.payload.menu_select.checked);

    const posted = Event.create(.{ .custom = .{ .code = @fromBackingInt(42) } }, 1_000);

    try testing.expectEqual(@as(u32, 42), @backingInt(posted.payload.custom.code));
    try testing.expectEqual(@as(u64, 1_000), posted.timestamp_ms);
}

test "every defined event kind is valid" {
    for (std.enums.values(Event.Kind)) |value| {
        try testing.expect(value.is_valid());
    }

    try testing.expectEqual(@as(usize, kind_count), std.enums.values(Event.Kind).len);
}

test "an event derives its kind from the payload" {
    const ticked = Event.create(.{ .timer_tick = .{ .id = 1, .count = 100 } }, 0);

    try testing.expectEqual(Event.Kind.timer_tick, ticked.kind());
    try testing.expectEqual(@as(u64, 100), ticked.payload.timer_tick.count);
}

test "event timestamps never move backwards" {
    var fake: platform.Fake = undefined;

    try fake.init(.{ .name = "events" });
    defer fake.deinit();

    const first = Event.create(.{ .app_init = {} }, fake.now_ms());
    const second = Event.create(.{ .app_init = {} }, fake.now_ms());

    try testing.expect(second.timestamp_ms >= first.timestamp_ms);
}
