# umbra

<p align="center">
    <em>A system tray application framework for Windows and Linux.</em>
</p>

<p align="center">
    <a href="build.zig.zon"><img alt="zig" src="https://img.shields.io/badge/zig-0.17.1%2B-blue.svg?style=flat-square"></a>
    <a href="docs/usage.md"><img alt="platform" src="https://img.shields.io/badge/platform-windows%20%7C%20linux-blue.svg?style=flat-square"></a>
    <a href="LICENSE"><img alt="license" src="https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square"></a>
</p>

<p align="center">
    <a href="docs/usage.md"><strong>Documentation</strong></a>
</p>

<br>

umbra provides the tray icon, menus, notifications and timers for an application, along with an event bus and file watching. The Windows backend uses Win32, and the Linux backend uses D-Bus and the StatusNotifierItem specification. A fake backend allows an application to be tested without a desktop.
