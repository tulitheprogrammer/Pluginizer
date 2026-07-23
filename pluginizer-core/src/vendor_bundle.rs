use std::path::Path;
use crate::toggle;
use crate::plugin_format::PluginFormat;
use crate::plugin_info::{PluginInfo, ScannedPlugin};
use crate::toggle::UNUSED_DIR_NAME;

// ---------------------------------------------------------------------------
// Waves
// ---------------------------------------------------------------------------

/// Handles Waves versioned plugin directories (`/Library/Application Support/Waves/Plug-Ins V{n}/`)
/// for `.bundle` items and wraps them as `ScannedPlugin` entries with format `.waves`.
pub struct WavesBundleHandler;

impl WavesBundleHandler {
    /// Versioned base directories (V13–V15).
    fn base_paths() -> Vec<std::path::PathBuf> {
        let app_support = std::path::PathBuf::from("/Library/Application Support");
        (13..=15)
            .map(|v| app_support.join(format!("Waves/Plug-Ins V{}", v)))
            .collect()
    }

    const SUBDIRS: &'static [&'static str] = &["audiounits", "vst3", "vst", "strikes"];

    /// Scan all known Waves directories and return `ScannedPlugin` entries.
    pub fn scan() -> Vec<ScannedPlugin> {
        let mut results = Vec::new();

        for base in Self::base_paths() {
            if !base.exists() {
                continue;
            }
            for sub in Self::SUBDIRS {
                let dir = base.join(sub);
                if !dir.exists() || !dir.is_dir() {
                    continue;
                }
                let entries = match std::fs::read_dir(&dir) {
                    Ok(e) => e,
                    Err(_) => continue,
                };

                for entry in entries.flatten() {
                    let path = entry.path();
                    if path.extension().and_then(|s| s.to_str()) != Some("bundle") {
                        continue;
                    }
                    let name = path
                        .file_stem()
                        .and_then(|s| s.to_str())
                        .unwrap_or("unknown")
                        .to_owned();

                    let unused_dir = dir.join(UNUSED_DIR_NAME);
                    let unused_path = unused_dir.join(path.file_name().unwrap());
                    let unused = if unused_path.exists() {
                        Some(unused_path.to_string_lossy().into_owned())
                    } else {
                        None
                    };

                    results.push(ScannedPlugin {
                        info: PluginInfo {
                            name,
                            identifier: format!("com.waves.{}", &results.len()),
                            version: "—".into(),
                            format: PluginFormat::Waves,
                            path: path.to_string_lossy().into_owned(),
                        },
                        unused_path: unused,
                    });
                }
            }
        }

        results
    }

    /// Toggle a Waves bundle.
    pub fn toggle(path: &Path, enable: bool) -> Result<(), toggle::ToggleError> {
        toggle::toggle_plugin_state(path, enable)
    }
}
