---
lat:
  require-code-mention: true
---

# Test Specifications

Test specs that must be referenced by `// @lat:` comments in test code.

## Core

Core Rust library tests covering the fundamental plugin management operations.

### Toggle Roundtrip

Verifies that `toggle_plugin_state` correctly disables a plugin (moves to disabled directory) and re-enables it (restores to original path). Ensures the legacy `(Unused)` directory is NOT created. [[pluginizer-core/src/toggle.rs]]

### Scan Recursive Empty Dir

Verifies that scanning an empty directory returns zero plugins without crashing. [[pluginizer-core/src/scanner.rs]]

### Identifier Root Strips Suffix

Confirms `identifier_root` removes `.vst3`, `.au`, `.clap` etc. suffixes from bundle identifiers. [[pluginizer-core/src/plugin_registry.rs]]

### Normalized Display Name

Confirms `normalized_display_name` strips parenthetical format hints from plugin names. [[pluginizer-core/src/plugin_registry.rs]]

### Registry Groups Multi-Format

Verifies that plugins with the same identifier root (e.g., VST3 + AU variants) are grouped into a single `PluginFamily`. [[pluginizer-core/src/plugin_registry.rs]]

### PluginSet Save/Load Roundtrip

Verifies that a named profile can be saved to disk, loaded back, and its entries match. [[pluginizer-core/src/plugin_set.rs]]

### PluginSet Create from Plugins

Verifies that `create_profile` correctly marks enabled and disabled plugin entries based on `unused_path`. [[pluginizer-core/src/plugin_set.rs]]

### PluginPath Returns Non-Empty

Verifies that `discover_directories` returns at least one search directory on all platforms. [[pluginizer-core/src/plugin_path.rs]]

### PluginPath Contains Expected Format Dirs

Verifies that the discovered directories contain the expected format subdirectories (VST3, Components/AU, CLAP) per platform. [[pluginizer-core/src/plugin_path.rs]]
