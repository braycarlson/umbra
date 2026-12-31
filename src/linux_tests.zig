test {
    _ = @import("platform/linux.zig");
    _ = @import("platform/linux/dbus/client.zig");
    _ = @import("platform/linux/dbus/client_fuzz.zig");
    _ = @import("platform/linux/dbus/variant.zig");
    _ = @import("platform/linux/dbus/wire.zig");
    _ = @import("platform/linux/dbus/wire_fuzz.zig");
    _ = @import("platform/linux/dispatch_fuzz.zig");
    _ = @import("platform/linux/file_chooser.zig");
    _ = @import("platform/linux/icon_table.zig");
    _ = @import("platform/linux/loop.zig");
    _ = @import("platform/linux/menu.zig");
    _ = @import("platform/linux/notification.zig");
    _ = @import("platform/linux/paths.zig");
    _ = @import("platform/linux/portal.zig");
    _ = @import("platform/linux/portal_fuzz.zig");
    _ = @import("platform/linux/post_queue.zig");
    _ = @import("platform/linux/shell.zig");
    _ = @import("platform/linux/sys.zig");
    _ = @import("platform/linux/time.zig");
    _ = @import("platform/linux/timer_table.zig");
    _ = @import("platform/linux/tray.zig");
    _ = @import("platform/linux/watcher.zig");
}
