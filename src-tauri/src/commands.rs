//! Tauri command layer — bridges the Tauri frontend to `pluginizer-core`.
//!
//! Each command is a thin async wrapper that catches errors and returns
//! serializable results.  The frontend (TypeScript / Svelte / Leptos) calls
//! these via `invoke()`.
//!
//! ## How it works
//!
//! ```text
//! Tauri WebView  ──invoke──>  Tauri Command  ──>  pluginizer-core function
//!     (JS/TS)                    (Rust)                    (Rust)
//! ```
//!
//! All core types (`PluginSet`, `ScannedPlugin`, etc.) derive `Serialize` /
//! `Deserialize` so they round-trip through Tauri's IPC automatically.

use pluginizer_core::{
    is_any_daw_running, plugin_is_enabled, toggle_plugin_state, PluginFamily, PluginSet,
    PluginSetDelta, PluginSetManager, PluginRegistryResolver, Scanner, ScannedPlugin,
};
use serde::Serialize;
use std::path::PathBuf;
use tauri;

// ---------------------------------------------------------------------------
// Scan
// ---------------------------------------------------------------------------

/// Scan all standard plugin directories and return the discovered plugins.
#[tauri::command]
pub async fn scan_plugins() -> Result<Vec<ScannedPlugin>, String> {
    Scanner::scan_all().map_err(|e| e.to_string())
}

// ---------------------------------------------------------------------------
// Toggle
// ---------------------------------------------------------------------------

/// Enable or disable a single plugin bundle.
#[tauri::command]
pub async fn toggle_plugin(path: String, enable: bool) -> Result<(), String> {
    toggle_plugin_state(std::path::Path::new(&path), enable).map_err(|e| e.to_string())
}

/// Check whether a plugin is currently enabled.
#[tauri::command]
pub async fn plugin_enabled(path: String) -> Result<Option<bool>, String> {
    Ok(plugin_is_enabled(std::path::Path::new(&path)))
}

// ---------------------------------------------------------------------------
// DAW guard
// ---------------------------------------------------------------------------

/// Returns `true` if a known DAW process is currently running.
#[tauri::command]
pub async fn is_daw_running() -> bool {
    is_any_daw_running()
}

// ---------------------------------------------------------------------------
// PluginFamily
// ---------------------------------------------------------------------------

/// Resolve a flat list of scanned plugins into grouped families.
#[tauri::command]
pub async fn resolve_families(plugins: Vec<ScannedPlugin>) -> Vec<PluginFamily> {
    let resolver = PluginRegistryResolver::new();
    resolver.resolve(plugins)
}

// ---------------------------------------------------------------------------
// Profiles (PluginSetManager)
// ---------------------------------------------------------------------------

/// Save a profile to disk.
#[tauri::command]
pub async fn save_profile(
    profile: PluginSet,
    storage_dir: Option<String>,
) -> Result<(), String> {
    let mgr = mgr(storage_dir);
    mgr.save(&profile).map_err(|e| e.to_string())
}

/// Load a named profile.
#[tauri::command]
pub async fn load_profile(
    name: String,
    storage_dir: Option<String>,
) -> Result<Option<PluginSet>, String> {
    let mgr = mgr(storage_dir);
    mgr.load(&name).map_err(|e| e.to_string())
}

/// List all available profile names.
#[tauri::command]
pub async fn list_profiles(storage_dir: Option<String>) -> Result<Vec<String>, String> {
    let mgr = mgr(storage_dir);
    mgr.list_profiles().map_err(|e| e.to_string())
}

/// Delete a named profile.
#[tauri::command]
pub async fn delete_profile(name: String, storage_dir: Option<String>) -> Result<(), String> {
    let mgr = mgr(storage_dir);
    mgr.delete(&name).map_err(|e| e.to_string())
}

/// Compute the delta between a profile and current disk state (dry run).
#[tauri::command]
pub async fn compute_delta(
    profile: PluginSet,
    storage_dir: Option<String>,
) -> Result<PluginSetDelta, String> {
    let mgr = mgr(storage_dir);
    mgr.compute_delta(&profile).map_err(|e| e.to_string())
}

/// Apply a profile's desired states (actual file moves).
#[tauri::command]
pub async fn apply_profile(profile: PluginSet, storage_dir: Option<String>) -> Result<(), String> {
    let mgr = mgr(storage_dir);
    mgr.apply(&profile).map_err(|e| e.to_string())
}

/// Create a `PluginSet` from current scanned plugins (without saving).
#[tauri::command]
pub async fn create_profile_from_scan(
    name: String,
    plugins: Vec<ScannedPlugin>,
    storage_dir: Option<String>,
) -> PluginSet {
    let mgr = mgr(storage_dir);
    mgr.create_profile(&name, &plugins)
}

// ---------------------------------------------------------------------------
// Helper
// ---------------------------------------------------------------------------

fn mgr(storage_dir: Option<String>) -> PluginSetManager {
    let dir = storage_dir.map(PathBuf::from);
    PluginSetManager::new(dir)
}
