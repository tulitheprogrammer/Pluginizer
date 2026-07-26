This directory defines the high-level concepts, business logic, and architecture of this project using markdown. It is managed by [lat.md](https://www.npmjs.com/package/lat.md) — a tool that anchors source code to these definitions. Install the `lat` command with `npm i -g lat.md` and run `lat --help`.

## Entries

All knowledge graph files in this directory, with brief descriptions.

- [[architecture]] — Two-codebase (Rust + Swift) plugin manager: scan pipeline, toggle contract, family grouping, DAW guard, version caching, file-system observer, build targets
- [[toggle]] — Centralized disabled-store directory, path computation, plugin-is-enabled probe, toggle contract (always pass original path), legacy (Unused) backward compatibility
- [[scanning]] — Full scan pipeline: standard directories → disabled-directory walk (path-remapped) → Waves bundles; stack-based traversal, deduplication, subprocess IPC
- [[registry]] — Family grouping via identifier root extraction and normalized display name, profile CRUD (PluginSet), delta computation, apply logic, version cache
- [[daw-monitor]] — DAW process detection (9 known DAWs), toggle-prevention guard, auto-scan suppression, Rust + Swift parity
- [[vendor]] — Waves proprietary `.bundle` handler: versioned directory scan, identifier convention, compatibility with the centralized toggle contract
- [[thumbnails]] — 6-level image selection priority (snapshot@2x → snapshot → _snapshot_ → icon → ≥16KB largest → largest overall)
- [[testing]] — Enforced test specs: toggle roundtrip, scan empty dir, identifier stripping, name normalization, multi-format grouping, profile CRUD, path discovery, thumbnail priority, Swift toggle/path tests
