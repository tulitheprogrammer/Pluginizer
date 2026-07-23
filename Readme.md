# Pluginizer

macOS plugin manager for VST3, Audio Unit, and CLAP plugins.

## Project Structure

```
PluginizerApp/       → Native macOS SwiftUI app (complete, ready to run)
src-tauri/           → Tauri v2 desktop app (needs a frontend first)
pluginizer-core/     → Rust shared library (used by the Tauri app)
PluginFileManager/   → Swift library (used by the native app)
PluginRegistry/      → Swift library (used by the native app)
PluginScannerEngine/ → Swift CLI entry point
```

## Run the Native macOS App (recommended — ready now)

The SwiftUI app is fully built. It shows a window with scanned plugins and a menu bar icon for quick toggle.

```sh
cd /Users/kingcrimson/Documents/repos/vst_scanner/PluginScannerEngine
swift run PluginizerApp
```

Or build first then run:

```sh
swift build
swift run PluginizerApp
```

## Run the Rust CLI Scanner

```sh
swift run PluginScannerEngine
```

This scans standard plugin directories and prints each discovered plugin as a JSON line to stdout.

## Run the Tauri App (needs a frontend first)

The Tauri app (`src-tauri/`) exposes the core functionality via IPC commands, but it has **no frontend yet**. You need to scaffold one first:

```sh
# From the project root, create a frontend (e.g. with Svelte)
npm create vite@latest . -- --template svelte   # or react, vanilla-ts, etc.
npm install @tauri-apps/api
npm install
npm run dev             # starts Vite dev server on :5173
```

Then in a separate terminal:

```sh
cd src-tauri
cargo tauri dev
```

TBD

swift run .build/debug/PluginizerApp

headroom proxy --port 8787 --openai-api-url http://127.0.0.1:3207/v1
lore run --bg

rustup update

ollama serve

pip install --upgrade headroom-ai
pip reinstall headroom-ai --python python3.13

lore upgrade
