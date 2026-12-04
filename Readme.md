# Pluginizer

macOS plugin manager for **VST3**, **Audio Unit (AU)**, and **CLAP** audio plugins. Two delivery modes: a native SwiftUI app (ready now) and a Tauri desktop shell (needs frontend work).

Pluginizer scans your plugin folders, groups every format of a product into one entry, and lets you disable, adopt, or install plugins. It drives vendors' **own** installers rather than repackaging their binaries, so authorisation and receipts stay with the vendor.

## Features

- **Scan** VST3, AU, CLAP, and Waves plugins, including disabled ones
- **Group** formats of the same product into a single family
- **Disable / enable** without moving files out of the plugin path permanently
- **Vendor attribution** across 10 vendors, with adoption records that write no files
- **Integrity checks** for missing, relocated, and silently reinstalled plugins
- **Managers sidebar** linking to each vendor's official manager and badging real updates
- **Assisted installs** with per-format selection and rollback

## Install the app

```sh
./build_app.sh          # release build + package + ad-hoc sign
open /Applications/Pluginizer.app
```

Requires macOS 14+ and Xcode 15+. The build is ad-hoc signed, which is fine for
running locally; distributing to another Mac needs a Developer ID and notarisation.

## Clean Slate Setup

```sh
# 1. Clone and enter the project
git clone https://github.com/tulitheprogrammer/Pluginizer.git
cd Pluginizer

# 2. Install system dependencies
#    - Xcode 15+ (macOS 14+)
#    - Rust stable toolchain (rustup)
#    - Node.js 18+
#    - Tauri CLI (separate from crate):
cargo install tauri-cli --version "^2"

# 3. Build everything
swift build                        # native Swift libraries + app
cargo build                        # Rust library + Tauri shell
cd frontend && npm install && cd .. # frontend deps

# 4. Run the native app
swift run PluginizerApp
```

> **Tip:** Use the built-in **Zed tasks** instead of manual commands — open the command palette and look for tasks prefixed with "Run native app", "Build all Rust", "Frontend dev server", etc. See `.zed/tasks.json`.

---

## Project Structure

```
Sources/
├── PluginFileManager/      Swift library — bundle detection, Info.plist parsing,
│                           toggle functions, vendor handlers (Waves, UAD)
├── PluginRegistry/         Swift library — persistence, category detection, profiles
├── PluginScannerEngine/    Swift CLI — scans & prints JSON lines to stdout
└── PluginizerApp/          Native macOS SwiftUI app (ready now)
    └── ViewModels/         PluginLibraryViewModel — scanning, toggle, profiles

Tests/
├── PluginFileManagerTests/
└── PluginRegistryTests/

pluginizer-core/            Rust library — scan, toggle, profiles (reused by Tauri)
src-tauri/                  Tauri v2 Rust shell + IPC commands (needs frontend)
frontend/                   React + Vite web frontend (scaffolded, needs Tauri bindings)

Package.swift               Swift Package Manager (native app)
Cargo.toml                  Rust workspace (members: pluginizer-core, src-tauri)
.lore.json                  Lore AI Gateway config
.lore.md                    Lore-managed long-term knowledge
```

---

## Run the Native macOS App (ready now)

```sh
swift run PluginizerApp
```

The app opens a **NavigationSplitView** with:

- **Sidebar** — filter by category (Instrument, Effect, Utility, Unknown), vendor, or view all / disabled only
- **Detail** — grid of plugin-family cards with per-format variant list, toggle button, disk size, format badge
- **Search** — custom `NSSearchField` in the toolbar (`.searchable(placement: .sidebar)` is broken on macOS — see Gotchas below)
- **Sort** — by name, size, format, last modified, or date added
- **Profiles** — save/load/apply named profiles (JSON), which store enabled/disabled state per plugin

### Architecture

| Component                   | Role                                                                                                                              |
| --------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `PluginScannerEngine` (CLI) | Scans plugin directories, emits JSON lines to stdout                                                                              |
| `PluginizerApp` (app)       | Spawns the CLI as a subprocess, streams JSON lines via `AsyncThrowingStream`, groups into families                                |
| `PluginLibraryViewModel`    | ObservableObject — scanning (via subprocess IPC), family grouping, toggle, profiles, DAW guard, auto-rescan on filesystem changes |
| `PluginFileManager`         | Bundle detection, Info.plist parsing, toggle functions, Waves/UAD vendor handlers                                                 |
| `PluginRegistry`            | Persistence, categories, PluginSet profile CRUD                                                                                   |

### Disabled Plugin Storage

Disabled plugins are moved **outside all DAW scan paths** to a centralized directory:

```
~/Library/Application Support/Pluginizer/Disabled/
```

Paths are mirrored under there, preserving the original directory structure:

```
~/Library/Application Support/Pluginizer/Disabled/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3
```

**Toggle contract:** Always pass the **original** (bundle) path to `togglePluginState(at:enable:)`. The function internally computes the disabled path. Never pass a pre-computed disabled path — this avoids path-mangling bugs.

**Re-enabling** reverts the move: the original parent directory is recreated if it was removed.

**Backward compatibility** with the legacy `(Unused)` sibling approach is maintained — the scanner still probes for plugins it finds in the disabled directory and remaps their paths.

### DAW Guard

Before any toggle, both Swift and Rust check if a known DAW is running:

- Logic Pro, Ableton Live, Reason, Pro Tools, REAPER, Cubase, Studio One

Toggles are blocked with an error message when a DAW is active. Auto-scans triggered by filesystem changes are also suppressed during toggle operations (via a count-based guard with a 5-second window).

### Vendor Bundle Handlers

| Vendor    | Handler              | Scan Paths                                                                                                 |
| --------- | -------------------- | ---------------------------------------------------------------------------------------------------------- |
| **Waves** | `WavesBundleHandler` | `/Library/Application Support/Waves/Plug-Ins V{13-15}/{audiounits,vst3,vst,strikes}/*.bundle`              |
| **UAD**   | `UADBundleHandler`   | `/Library/Application Support/UAD/Plug-Ins/*.bundle`, `~/Library/Audio/Plug-Ins/VST3/*.bundle`, components |

Both handlers use the same centralized `disabledPath(for:)` / `disabledDirectory` for toggle — not the old `(Unused)` sibling approach.

### File-System Observer

The app uses `FileSystemObserverService` (backed by `FSEventStream`) to detect plugin directory changes and auto-rescan after a 1.5-second debounce. Rescans are suppressed during toggle operations.

---

## Run the Rust CLI Scanner

```sh
swift run PluginScannerEngine
```

Scans standard plugin directories + disabled directory + Waves bundles, printing each discovered plugin as a JSON line.

---

## Plugin Directories Scanned

| Format   | System                               | User                                                                  |
| -------- | ------------------------------------ | --------------------------------------------------------------------- |
| VST3     | `/Library/Audio/Plug-Ins/VST3`       | `~/Library/Audio/Plug-Ins/VST3`                                       |
| AU       | `/Library/Audio/Plug-Ins/Components` | `~/Library/Audio/Plug-Ins/Components`                                 |
| CLAP     | `/Library/Audio/Plug-Ins/CLAP`       | `~/Library/Audio/Plug-Ins/CLAP`                                       |
| Disabled | —                                    | `~/Library/Application Support/Pluginizer/Disabled/` (paths remapped) |

---

## Run the Tauri App (needs frontend work)

The Tauri app (`src-tauri/`) exposes scanner and toggle functionality via IPC commands, but has **no frontend integration** yet.

```sh
# Install frontend deps
cd frontend
npm install
npm install @tauri-apps/api

# Start dev servers (separate terminals)
cd frontend && npm run dev           # Vite dev server on :5173
cd src-tauri && cargo tauri dev      # Tauri desktop shell + webview
```

---

## Build Commands

| Target                 | Command                                                     |
| ---------------------- | ----------------------------------------------------------- |
| Native app (Swift)     | `swift build`                                               |
| Native app + run       | `swift run PluginizerApp`                                   |
| Rust library only      | `cargo build -p pluginizer-core`                            |
| All Rust (lib + tauri) | `cargo build`                                               |
| Tauri app              | `cd src-tauri && cargo tauri build`                         |
| Swift tests            | `swift test`                                                |
| Frontend deps          | `cd frontend && npm install && npm install @tauri-apps/api` |

---

## lat.md Knowledge Graph

This project uses [`lat.md`](https://www.npmjs.com/package/lat.md) for structured architecture, module, and test spec documentation. Specs live in `lat.md/` and are validated by `lat check`.

**Add to another project:**

```sh
cd your-other-project
ai-stack setup-lat
```

---

## Gotchas

### macOS NavigationSplitView search field

Using `.searchable(placement: .sidebar)` on a `List` inside `NavigationSplitView`'s sidebar does **not** display a visible search field because the sidebar lacks a toolbar. The app works around this with a custom `NSViewRepresentable` wrapping `NSSearchField` placed in the toolbar.

### Tauri CLI is separate from the crate

`cargo-tauri` must be installed separately: `cargo install tauri-cli --version "^2"`. Having `tauri` as a Cargo.toml dependency only provides Rust bindings, not the `cargo tauri` command.

### Frontend needs @tauri-apps/api

The Vite React scaffold does not include `@tauri-apps/api` by default. Install it: `npm install @tauri-apps/api` in the frontend directory.

### Scanning disabled directory — path remapping

Calling `read_plist` on a bundle already inside the disabled directory returns a **double-nested** disabled path for `unused_path`. Fix: `scan_disabled_and_remap` in Rust (and the equivalent in Swift's `main.swift`) overrides `unused_path` after `read_plist`, setting it to the actual disabled path while keeping `info.path` as the original location.
