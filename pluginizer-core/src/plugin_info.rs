use serde::{Deserialize, Serialize};
use crate::plugin_format::PluginFormat;

/// Metadata extracted from a plugin bundle's Info.plist.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginInfo {
    pub name: String,
    pub identifier: String,
    pub version: String,
    pub format: PluginFormat,
    pub path: String,
}

/// A plugin that was discovered during scanning, with optional disabled state.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScannedPlugin {
    pub info: PluginInfo,
    /// Filesystem path in the disabled directory if this plugin was toggled off.
    pub unused_path: Option<String>,
    /// Absolute path to a thumbnail image found inside the bundle's Resources/.
    /// Typically `Contents/Resources/snapshot.png` for VST3 bundles.
    pub thumbnail_path: Option<String>,
}
