// @lat: [[architecture#Module Map]]
//! pluginizer-core: cross-platform audio-plugin management library.
//!
//! ## Modules
//!
//! | Module | Responsibility |
//! |---|---|
//! | [`plugin_format`]  | Audio-plugin format enum (`Vst3`, `Au`, `Clap`, `Waves`) |
//! | [`plugin_path`]    | Standard search paths per platform |
//! | [`plugin_info`]    | Metadata structs (`PluginInfo`, `ScannedPlugin`) |
//! | [`daw_monitor`]    | DAW-process detection guard |
//! | [`toggle`]         | Move plugins to/from centralized disabled-store directory |
//! | [`vendor_bundle`]  | Proprietary bundle handlers (Waves, etc.) |
//! | [`plugin_registry`]| Family grouping, identifier normalisation |
//! | [`plugin_set`]     | JSON-profile CRUD, delta computation, apply |
//! | [`scanner`]        | Filesystem walker + Info.plist reader |

pub mod plugin_format;
pub mod plugin_path;
pub mod plugin_info;
pub mod daw_monitor;
pub mod toggle;
pub mod vendor_bundle;
pub mod plugin_registry;
pub mod plugin_set;
pub mod scanner;

// Convenience re-exports for Tauri command layer.
pub use plugin_format::PluginFormat;
pub use plugin_info::{PluginInfo, ScannedPlugin};
pub use plugin_path::PluginPath;
pub use toggle::toggle_plugin_state;
pub use daw_monitor::is_any_daw_running;
pub use plugin_registry::{PluginFamily, PluginRegistryResolver};
pub use plugin_set::{
    PluginSetEntry, PluginSet, EntryChange, PluginSetDelta, PluginSetManager, PluginSetError,
    PluginSetErrorEntry,
};
pub use scanner::{Scanner, ScannerError};
pub use toggle::plugin_is_enabled;
pub use vendor_bundle::WavesBundleHandler;
