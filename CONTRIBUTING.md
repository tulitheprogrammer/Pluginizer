# Contributing

## Build and test

```sh
swift build                                    # libraries + both executables
swift test                                     # 150 tests
./build_app.sh                                 # release build, package, install
```

Run `swift test` before opening a pull request. There are no external services
required; network-dependent behaviour is tested against stubbed `URLProtocol`
handlers, so the suite runs offline.

## Project layout

| Path | Purpose |
| --- | --- |
| `Sources/PluginFileManager` | Bundle detection, Info.plist parsing, vendor handling, install pipeline |
| `Sources/PluginRegistry` | Adoption records and integrity reconciliation |
| `Sources/PluginScannerEngine` | CLI scanner that emits one JSON line per plugin |
| `Sources/PluginizerApp` | SwiftUI app |
| `Tests/` | Swift Testing / XCTest suites |
| `lat.md/` | Living documentation — read before changing behaviour |
| `pluginizer-core`, `src-tauri`, `frontend` | Optional Tauri shell |

## Ground rules

- **Never delete a user's files.** Disabling moves a plugin into a mirror; rollback
  removes only paths that did not exist before the install.
- **The vendor's installer stays authoritative.** Do not extract or repackage vendor
  binaries.
- **No false update badges.** A badge appears only for a verified newer version;
  anything unparsed reports `unknown`.
- **Verify against the real thing.** Parsers here are built from real receipts, real
  product pages, and live API responses — not from guesses. If you change a parser,
  include the real sample that justifies it.

## Documentation

Behaviour changes belong in `lat.md/`. Run `npx lat.md@latest check` to validate.
