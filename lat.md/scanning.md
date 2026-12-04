# Plugin Scanning

The scanner walks standard plugin directories, the disabled directory, and Waves vendor paths, emitting deduplicated `ScannedPlugin` entries.

## Scan Order

Plugins are discovered from three sources in sequence.

1. **Standard directories** — system + user for VST3, AU, CLAP (6 paths on macOS)
2. **Disabled directory** — path-remapped to original locations
3. **Waves bundles** — per-plugin payloads in versioned `/Applications/Waves/Plug-Ins V{n}/` directories

## Full Scan Flow

Implemented in `pluginizer-core/src/scanner.rs` and `Sources/PluginScannerEngine/main.swift`:

1. Resolve symlinks in standard directories
2. Walk each directory with a stack-based (non-recursive) traversal
3. Read `Contents/Info.plist` from each bundle to extract metadata
4. Deduplicate by absolute path using a `HashSet<String>` / `Set<String>`
5. Walk [[toggle#Disabled Directory]] with path remapping via [[toggle#revert_disabled_path / revertDisabledPath]]
6. Append [[vendor#Waves Bundle Handler]] entries

## Disabled-Directory Walk

Overrides both `info.path` (original location) and `unused_path` (actual disabled path) after `read_plist`. This is necessary because calling `read_plist` on a bundle already inside the disabled directory produces a double-nested disabled path.

## Subprocess IPC (Swift)

The native app spawns `PluginScannerEngine` CLI as a subprocess and reads its stdout line-by-line via `AsyncThrowingStream`. Each line is a JSON-encoded `ScannedPlugin`. The stream yields to `addPlugin` for incremental family grouping.

## Deduplication Strategy

A single `seenOriginalPaths` set across all scan stages ensures no plugin is emitted twice, even if it appears in both a standard directory and the disabled directory.
