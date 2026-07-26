# Plugin Toggle

Disabling a plugin moves its bundle outside all DAW scan paths so the DAW no longer loads it. Re-enabling moves the bundle back to its original location. Both Swift and Rust implementations are identical in behavior.

## Disabled Directory

Centralized directory outside all DAW scan paths:

- macOS: `~/Library/Application Support/Pluginizer/Disabled/`
- Linux: `~/.local/share/Pluginizer/Disabled/`
- Windows: `%APPDATA%/Pluginizer/Disabled/`
- Fallback: `/tmp/PluginizerDisabled/`

Paths are mirrored under this directory preserving the original structure:

```
~/Library/Application Support/Pluginizer/Disabled/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3
```

## disabled_path / disabledPath

Strips the leading `/` from an absolute plugin path and joins it under `disabledDirectory`. Implemented in `pluginizer-core/src/toggle.rs` as `disabled_path()` and in `PluginFileManager.swift` as `disabledPath(for:)`.

## revert_disabled_path / revertDisabledPath

Reconstructs the original absolute path from a path inside the disabled directory by prepending `/` and stripping the disabled directory prefix. Used by [[scanning#Disabled-Directory Walk]] to emit plugins with their original paths.

## Toggle Contract

Always pass the original bundle path to toggle functions. The function internally computes the disabled path via `disabled_path(source_path)`. Never pass a pre-computed disabled path.

- Swift: `togglePluginState(at sourceURL: URL, enable: Bool) throws`
- Rust: `toggle_plugin_state(source_path: &Path, enable: bool) -> Result<(), ToggleError>`

Both check for running DAWs before moving files.

## plugin_is_enabled / pluginIsEnabled

Checks if a bundle exists at its original path (enabled) or at the disabled mirror (disabled). Returns `None` / `nil` if the plugin is not found anywhere — used by [[registry#Profile Delta Computation]] to skip uninstalled plugins.

## Legacy (Unused) Backward Compatibility

The scanner probes for plugins in legacy `(Unused)` sibling directories and remaps their paths. The toggle system only writes to the centralized disabled directory, not `(Unused)`.
