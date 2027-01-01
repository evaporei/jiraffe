# Jiraffe GPUI (`crates/jiraffe-gpui`)

Cross-platform (**macOS**, **Windows**, **Linux**) GPU-accelerated pure-Rust desktop client for Jiraffe built on Zed's **GPUI** (`gpui-kit 1.2` / `gpui 0.3`) directly over the shared [`jiraffe-core`](../jiraffe-core) crate (zero FFI).

## Quick Start

### Demo Mode (no credentials needed)
```bash
cargo run -p jiraffe-gpui --release -- --demo
```

### Live Jira / Tempo Mode
Reads `.env` or OS Keychain / Credential Manager / Secret Service settings (configurable via **Settings** `Cmd/Ctrl+,`):
```bash
cargo run -p jiraffe-gpui --release
```

### Headless Smoke Verification
```bash
cargo run -p jiraffe-gpui -- --demo-smoke
```

## Platform Prerequisites

- **macOS (Metal)**: Full Xcode installed (`xcode-select -p` pointing to `/Applications/Xcode.app/Contents/Developer` so `xcrun metal` is available) and stable Rust.
- **Windows (Direct3D 11)**: Visual Studio 2022 Build Tools with *Desktop development with C++* (`-msvc` Rust toolchain) and CMake.
- **Linux (Vulkan + Wayland/X11)**: Working Vulkan driver plus system dev libraries (`libfontconfig-dev`, `libwayland-dev`, `libxkbcommon-x11-dev`, `libx11-xcb-dev`, `libvulkan1`).

## Keyboard Shortcuts

- `Cmd/Ctrl + K`: Quick Open (ticket keys, Jira URLs, board & live search)
- `Cmd/Ctrl + Left` / `Cmd/Ctrl + Right` (or `Cmd+[` / `Cmd+]`): Back / Forward navigation
- `Cmd/Ctrl + B`: Toggle Sidebar
- `Cmd/Ctrl + L`: Copy active Jira URL
- `Cmd/Ctrl + R`: Refresh active view
- `Cmd/Ctrl + F`: Find in active ticket
- `Cmd + W`: Close active ticket tab
- `Cmd/Ctrl + ,`: Settings
- `Esc`: Dismiss modal / overlay
