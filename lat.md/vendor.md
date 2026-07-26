# Vendor Bundle Handlers

Proprietary plugin formats that don't follow the standard `.vst3`/`.component`/`.clap` bundle structure.

## Waves Bundle Handler

Scans versioned Waves directories (`/Library/Application Support/Waves/Plug-Ins V{13-15}`) for `.bundle` items.

### Subdirectory Structure

Each Waves version folder contains: `audiounits`, `vst3`, `vst`, `strikes`.

### Identifier Convention

Waves bundles don't carry standard Info.plist files. The handler assigns `com.waves.{name}` as the identifier and `"—"` as the version string.

### Toggle

Waves bundles use the same [[toggle#Toggle Contract]] — `togglePluginState` moves them to the centralized [[toggle#Disabled Directory]].

### Known Limitations

Waves bundles lack certain standard metadata and structure.

- No version or category information available (proprietary format)
- No thumbnail discovery (no standard Resources/ directory)
