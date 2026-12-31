# Usage

This page describes how to create a system tray application.

This example adds an icon to the system tray. The menu contains one item, which closes the application:

```zig
const Example = struct {
    app: *umbra.App,

    pub fn on_menu_select(example: *Example, selection: umbra.Event.Selection) void {
        if (selection.id == 1) example.app.quit();
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try init.arena.allocator().create(umbra.App);

    try app.init(.{ .name = "Example" });
    defer app.deinit();

    _ = try umbra.IconBuilder.init(&app.icons).stock("default", .application).done();
    _ = try umbra.MenuBuilder.init(&app.menu).action(1, "Quit").done();

    var example = Example{ .app = app };

    try app.bus.attach(Example, &example);
    try app.run();
}
```

`run` blocks until the application is closed. An `App` requires about 1.5 MB on Linux. Allocate it on the heap, as in the example.

`examples/basic.zig` is a complete program with several icons, a menu and a timer. To cross-compile for Windows, use `-Dtarget=x86_64-windows-gnu`.

## Events

`attach` registers a pointer to your type as a listener. When an event occurs, the function with the corresponding name is called. Only define the functions that you require:

| Function | Event |
|---|---|
| `on_app_init` | The application has started. |
| `on_app_shutdown` | The application is about to close. |
| `on_menu_select` | A menu item was selected. |
| `on_menu_show` | The menu was opened. |
| `on_tray_left_click` | The icon was clicked. |
| `on_tray_right_click` | The icon was right-clicked. |
| `on_tray_double_click` | The icon was double-clicked. |
| `on_timer_tick` | The interval of a timer has elapsed. |
| `on_custom` | An event was posted from another thread with `app.post`. |

## Directories

`App.config_dir` and `App.state_dir` return the configuration and state directories of the application. They can be called before `init`, such as to open a log file:

```zig
var buffer: [umbra.limits.path_bytes_max]u8 = undefined;

const state = try umbra.App.state_dir(io, &buffer, "Example");
```

## Notifications

```zig
try app.notifier.send(.{
    .body = "The settings are saved.",
    .icon_name = "example",
    .title = "Example",
});
```

On Linux, `icon_name` is the `Icon` value in the desktop entry of your application. If it is not set, the icon depends on the kind of notification. It is ignored on Windows.

## File Dialog

A `FileChooser` opens the native file dialog of the desktop. It is only available on Linux. If the application also supports Windows, check `umbra.FileChooser.supported` first:

```zig
const chooser = try allocator.create(umbra.FileChooser);
defer allocator.destroy(chooser);

try chooser.init();
defer chooser.deinit();

const filters = [_]umbra.FileChooser.Filter{
    .{ .mime_types = &.{ "image/png", "image/jpeg" }, .name = "Images" },
};

var buffer: [umbra.limits.path_bytes_max]u8 = undefined;

switch (try chooser.open_file(&.{ .filters = &filters, .title = "Open Image" }, &buffer)) {
    .cancelled => {},
    .chosen => |path| open(path),
}
```

`open_file` blocks until the user selects a file or closes the dialog. If your application has a window, call it from a background thread. `cancel` closes the dialog.

| Option | Description |
|---|---|
| `directory` | The user selects a directory instead of a file. It cannot be used with `filters`. |
| `filters` | The types of files that are displayed. |
| `parent` | The window that the dialog belongs to. The value is `x11:` and the ID of the window in hexadecimal. |
| `title` | The title of the dialog. |

## Testing

`umbra.AppType(umbra.Fake)` has the same functions as `umbra.App`, but it does not require a desktop. The test sends the events and advances the clock. To test an error, call `app.platform.fault.arm(.tray_create)` before `run`.
