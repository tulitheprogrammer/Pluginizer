# Architecture

Pluginizer discovers, toggles, and profiles audio plugins across VST3, AU, and CLAP formats. Ships as a SwiftUI app and a Rust-backed Tauri shell.

## Codebase Layout

Two parallel codebases — Swift and Rust — implement the same domain model and toggle contract. The Rust `pluginizer-core` library is consumed by the Tauri shell; the Swift `PluginFileManager` library is consumed by the native app and CLI. [[architecture#Cross-Language Parity]]

```
Sources/
  PluginFileManager/     Swift — bundle detection, Info.plist, toggle, vendor handlers
  PluginRegistry/        Swift — persistence, category detection, profiles
  PluginScannerEngine/   Swift CLI — scans & prints JSON lines to stdout
  PluginizerApp/         Native SwiftUI app (ready now)

pluginizer-core/         Rust library — scan, toggle, profiles, DAW monitor
src-tauri/               Tauri v2 Rust shell + IPC commands (needs frontend)
frontend/                React + Vite web frontend (scaffolded)
```

## Module Map

The Rust library provides 9 modules, each with a Swift counterpart.

| Rust module       | Swift equivalent                       | Responsibility                                   |
| ----------------- | -------------------------------------- | ------------------------------------------------ |
| `plugin_format`   | `PluginFormat` enum                    | Audio-plugin format enum (Vst3, Au, Clap, Waves) |
| `plugin_path`     | `PluginPath` enum                      | Standard search paths per platform               |
| `plugin_info`     | `PluginInfo` / `ScannedPlugin` structs | Metadata structs                                 |
| `scanner`         | `PluginScanner` actor                  | Filesystem walker + Info.plist reader            |
| `toggle`          | `togglePluginState`                    | Move plugins to/from centralized disabled-store  |
| `daw_monitor`     | `isAnyDAWRunning`                      | DAW-process detection guard                      |
| `vendor_bundle`   | `WavesDirectoryHandler`                | Proprietary bundle handlers (Waves)              |
| —                 | `VendorDetector`                       | Vendor attribution + manager-app detection      |
| —                 | `ManagedPluginStore`                   | Adoption records, provenance, staleness         |
| `plugin_registry` | `PluginRegistryResolver`               | Family grouping, identifier normalisation        |
| `plugin_set`      | `PluginSetManager`                     | JSON-profile CRUD, delta computation, apply      |

## Scan Pipeline

1. Walk standard directories (system + user for VST3, AU, CLAP)
2. Walk the disabled directory — remap paths back to original locations
3. Walk Waves vendor paths
4. Deduplicate by absolute path; emit deduplicated `ScannedPlugin` list
5. Group into `PluginFamily` entities by identifier root + normalized name

Cross-reference: [[scanning#Full Scan Flow]]

## Toggle Contract

Toggle functions receive only the **original** bundle path and internally compute the disabled path. Never pass a pre-computed disabled path — this invariant avoids nested-path bugs.

See [[toggle#Toggle Contract]] for full details.

## Cross-Language Parity

Both Swift and Rust implement identical:

- [[toggle#disabled_path / disabledPath]] — absolute → disabled mirror
- [[toggle#revert_disabled_path / revertDisabledPath]] — disabled → original
- [[daw-monitor#DAW Detection]] — DAW process check
- [[thumbnails#Thumbnail Selection]] — image priority hierarchy
- [[toggle#plugin_is_enabled / pluginIsEnabled]] — existence probe in both locations

The `lat check` tool enforces that code-level equivalents are consistent.

## Family Grouping

[[registry#Identifier Root Extraction]] strips format suffixes (`.vst3`, `.au`, `.clap`) from bundle identifiers to group multi-format variants of the same plugin into a single [[registry#PluginFamily]] entity.

## DAW Guard

Every toggle function first checks for running DAW processes and refuses to move files while a DAW is active. Auto-scans triggered by filesystem changes are also suppressed during toggle operations (count-based guard with a 5-second window).

## Version Caching

The version cache persists the highest seen version per family (identifier root) in a JSON file. On each scan the cache is refreshed; families with a variant below the cached version are marked as outdated.

## File-System Observer

`FileSystemObserverService` (backed by FSEventStream) watches plugin directories and triggers an auto-rescan after a 1.5-second debounce. Rescans are suppressed during toggle operations.

## Build Targets

Commands to build each component of the project.

| Target                 | Command                           |
| ---------------------- | --------------------------------- |
| Native app (Swift)     | `swift build`                     |
| Rust library           | `cargo build -p pluginizer-core`  |
| All Rust (lib + Tauri) | `cargo build`                     |
| Tauri dev              | `cd src-tauri && cargo tauri dev` |
| Swift tests            | `swift test`                      |
