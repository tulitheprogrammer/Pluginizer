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

/// A plugin that was discovered during scanning, with optional `(Unused)` state.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ScannedPlugin {
    pub info: PluginInfo,
    /// Filesystem path of the `(Unused)` sibling if this plugin was toggled off.
    pub unused_path: Option<String>,
}
