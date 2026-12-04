use std::path::Path;

use crate::plugin_format::PluginFormat;
use crate::plugin_info::{PluginInfo, ScannedPlugin};
use crate::toggle;

// ---------------------------------------------------------------------------
// Waves
// ---------------------------------------------------------------------------

/// Canonical on-disk layout of a Waves installation.
///
/// Waves splits each plugin into a per-plugin `Name.bundle` (loaded by
/// `WaveShell*.vst3` / `.component` / `.vst`) stored in a versioned directory:
///
///   /Applications/Waves/Plug-Ins V{n}/Name.bundle
///   /Applications/Waves/WaveShells V{n}/WaveShell1-VST3 {ver}.vst3
///
/// Older installs placed bundles in nested `audiounits` / `vst3` / `vst`
/// subdirectories instead, so both shapes are probed.
pub mod waves_installation {
    use std::path::{Path, PathBuf};

    /// Highest Waves major version worth probing.
    const NEWEST_VERSION: u32 = 30;
    /// Newest version whose bundles still shipped in per-format subdirectories.
    const NEWEST_NESTED_LAYOUT: u32 = 10;

    const NESTED_SUBDIRS: &[&str] = &["audiounits", "vst3", "vst", "strikes"];

    /// Versioned base directories that exist on disk, newest first.
    pub fn version_directories() -> Vec<PathBuf> {
        let roots = [
            PathBuf::from("/Applications/Waves"),
            PathBuf::from("/Library/Application Support/Waves"),
        ];

        let mut dirs = Vec::new();
        for root in roots {
            for version in (1..=NEWEST_VERSION).rev() {
                let dir = root.join(format!("Plug-Ins V{}", version));
                if dir.is_dir() {
                    dirs.push(dir);
                }
            }
        }
        dirs
    }

    /// Parse the `V{n}` suffix of a versioned directory name.
    fn version_number(directory: &Path) -> Option<u32> {
        let name = directory.file_name()?.to_str()?;
        let (_, version) = name.rsplit_once(" V")?;
        version.parse().ok()
    }

    /// All `.bundle` payloads under a single versioned directory.
    pub fn bundles(version_directory: &Path) -> Vec<PathBuf> {
        let mut found = Vec::new();

        collect_into(version_directory, &mut found);

        if let Some(version) = version_number(version_directory) {
            if version <= NEWEST_NESTED_LAYOUT {
                for sub in NESTED_SUBDIRS {
                    let dir = version_directory.join(sub);
                    if dir.is_dir() {
                        collect_into(&dir, &mut found);
                    }
                }
            }
        }

        found.sort();
        found
    }

    fn collect_into(dir: &Path, found: &mut Vec<PathBuf>) {
        let Ok(entries) = std::fs::read_dir(dir) else {
            return;
        };
        for entry in entries.flatten() {
            let path = entry.path();
            if path.extension().and_then(|s| s.to_str()) == Some("bundle") {
                found.push(path);
            }
        }
    }
}

/// Handles Waves plugin bundles.
///
/// Waves stores per-plugin payloads in versioned directories under
/// `/Applications/Waves`; those payloads are loaded by `WaveShell*.vst3`
/// rather than scanned by the DAW directly.
pub struct WavesBundleHandler;

impl WavesBundleHandler {
    /// Build a `ScannedPlugin` for a Waves bundle, preferring real Info.plist metadata.
    ///
    /// Waves bundles ship `Contents/Info.plist` with e.g.
    /// `CFBundleIdentifier = com.WavesAudio.Brauer Motion.16.7.33`.
    fn read_metadata(path: &Path) -> PluginInfo {
        let fallback_name = path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("unknown")
            .to_owned();

        let plist_path = path.join("Contents/Info.plist");
        let plist = plist::from_file::<_, plist::Dictionary>(&plist_path).ok();

        let get_string = |key: &str| -> Option<String> {
            plist
                .as_ref()
                .and_then(|d| d.get(key))
                .and_then(|v| v.as_string())
                .map(|s| s.to_owned())
        };

        let name = get_string("CFBundleName").unwrap_or_else(|| fallback_name.clone());
        let identifier = get_string("CFBundleIdentifier")
            .unwrap_or_else(|| format!("com.waves.{}", fallback_name));
        let version = get_string("CFBundleShortVersionString")
            .or_else(|| get_string("CFBundleVersion"))
            .unwrap_or_else(|| "—".to_owned());

        PluginInfo {
            name,
            identifier,
            version,
            format: PluginFormat::Waves,
            path: path.to_string_lossy().into_owned(),
        }
    }

    /// Scan all known Waves directories and return `ScannedPlugin` entries.
    pub fn scan() -> Vec<ScannedPlugin> {
        let mut results: Vec<ScannedPlugin> = Vec::new();
        let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();

        for base in waves_installation::version_directories() {
            for path in waves_installation::bundles(&base) {
                let info = Self::read_metadata(&path);
                if !seen.insert(info.path.clone()) {
                    continue;
                }
                let disabled = toggle::disabled_path(&path);
                let unused = disabled
                    .exists()
                    .then(|| disabled.to_string_lossy().into_owned());
                results.push(ScannedPlugin {
                    info,
                    unused_path: unused,
                    thumbnail_path: None,
                });
            }
        }

        // Toggled-off bundles live in the disabled mirror; surface them at their
        // original path so the library still lists them.
        let disabled_root = toggle::disabled_dir().join("Applications/Waves");
        if let Ok(entries) = std::fs::read_dir(&disabled_root) {
            for entry in entries.flatten() {
                let version_dir = entry.path();
                let is_version_dir = version_dir
                    .file_name()
                    .and_then(|s| s.to_str())
                    .is_some_and(|n| n.starts_with("Plug-Ins V"));
                if !is_version_dir {
                    continue;
                }

                for disabled_bundle in waves_installation::bundles(&version_dir) {
                    let original = toggle::revert_disabled_path(&disabled_bundle);
                    let info = Self::read_metadata(&original);
                    if !seen.insert(info.path.clone()) {
                        continue;
                    }
                    results.push(ScannedPlugin {
                        info,
                        unused_path: Some(disabled_bundle.to_string_lossy().into_owned()),
                        thumbnail_path: None,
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
