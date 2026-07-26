# Plugin Registry

Grouping, persistence, and profile management for discovered plugins.

## Identifier Root Extraction

Removes known format suffixes (`.vst3`, `.vst`, `.au`, `.clap`, `.component`, `.aax`) from bundle identifiers:

```
com.valhalla.ValhallaRoom.vst3 → com.valhalla.ValhallaRoom
com.u-he.Diva.au → com.u-he.Diva
```

This enables [[architecture#Family Grouping]] across formats that share the same plugin with different bundle identifiers.

## Normalized Display Name

Strips parenthetical format hints from plugin names for matching:

```
ValhallaRoom (VST3) → ValhallaRoom
Diva (AU) → Diva
```

## PluginFamily

A logical plugin with one or more variants. Each variant corresponds to a different audio format (e.g., VST3 + AU).

Key properties: `name`, `identifier_root`, `variants`, `available_formats`, `is_fully_enabled`, `disabled_variants`, `enabled_variants`.

## Profile System

Named JSON files storing enabled/disabled state per plugin. Stored at `~/Library/Application Support/Pluginizer/*.json`.

| Component          | Responsibility                                                    |
| ------------------ | ----------------------------------------------------------------- |
| `PluginSet`        | Named profile with entries and timestamps                         |
| `PluginSetEntry`   | Single plugin's desired state (identifier, format, path, enabled) |
| `PluginSetDelta`   | Computed divergence between profile and disk state                |
| `PluginSetManager` | CRUD + delta + apply                                              |

## Profile Delta Computation

For each entry in a profile, compares `plugin_is_enabled(path)` against the profile's target. Produces a list of `EntryChange` items. Skips entries for plugins no longer found on disk (uninstalled).

## Profile Apply

Iterates all entries, calling [[toggle]] for each divergence. Does not stop on first failure — aggregates partial failures into `PluginSetError::PartialFailure`.

## VersionCache

Persists the highest version seen per family (keyed by identifier root) in a JSON file. Updated on every scan. Used to detect [[architecture#Version Caching]] for the outdated-plugin badge in the UI.

## Outdated Detection

A family is marked outdated when at least one variant's version is lower than the cached latest version for its identifier root. The UI shows a badge on outdated families.
