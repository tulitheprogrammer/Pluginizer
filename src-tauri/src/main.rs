// Prevents additional console window on Windows in release.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod commands;

use commands::*;

fn main() {
    tauri::Builder::default()
        .invoke_handler(tauri::generate_handler![
            scan_plugins,
            toggle_plugin,
            plugin_enabled,
            is_daw_running,
            resolve_families,
            save_profile,
            load_profile,
            list_profiles,
            delete_profile,
            compute_delta,
            apply_profile,
            create_profile_from_scan,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
