use std::path::{Path, PathBuf};
use std::collections::HashSet;

use crate::plugin_format::PluginFormat;
use crate::plugin_info::{PluginInfo, ScannedPlugin};
use crate::plugin_path::PluginPath;
use crate::toggle::UNUSED_DIR_NAME;
use crate::vendor_bundle::WavesBundleHandler;

/// Recursive scanner that walks plugin directories, reads Info.plist files,
/// and emits `ScannedPlugin` items.
pub struct Scanner;

impl Scanner {
    /// Perform a full scan of all standard directories and known vendor paths.
    ///
    /// Returns deduplicated (by absolute path) `ScannedPlugin` entries, with
    /// Waves bundles appended at the end.
    pub fn scan_all() -> Result<Vec<ScannedPlugin>, ScannerError> {
        let mut dirs = PluginPath::discover_directories();
        // Resolve symlinks
        let dirs: Vec<PathBuf> = dirs.into_iter().map(|d| {
            d.canonicalize().unwrap_or(d)
        }).collect();

        let mut all: Vec<ScannedPlugin> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();

        for dir in &dirs {
            if !dir.exists() {
                continue;
            }
            let plugins = Self::scan_recursive(dir)?;
            for plugin in plugins {
                let abs = &plugin.info.path;
                if seen.insert(abs.clone()) {
                    all.push(plugin);
                }
            }
        }

        // Waves bundles
        for plugin in WavesBundleHandler::scan() {
            let abs = &plugin.info.path;
            if seen.insert(abs.clone()) {
                all.push(plugin);
            }
        }

        Ok(all)
    }

    /// Recursively walk a directory and extract bundles with their Info.plist.
    fn scan_recursive(root: &Path) -> Result<Vec<ScannedPlugin>, ScannerError> {
        let mut results = Vec::new();

        // Use a stack-based walk (not recursion) to avoid overflow on deep trees.
        let mut stack: Vec<PathBuf> = vec![root.to_path_buf()];

        while let Some(dir) = stack.pop() {
            let entries = match std::fs::read_dir(&dir) {
                Ok(e) => e,
                Err(_) => continue,
            };

            for entry in entries.flatten() {
                let path = entry.path();

                if path.is_dir() {
                    let ext = path.extension().and_then(|s| s.to_str()).unwrap_or("");
                    let is_bundle = matches!(ext, "vst3" | "component" | "clap" | "bundle");

                    if is_bundle {
                        // Read Info.plist for standard formats
                        if let Some(plugin) = Self::read_plist(&path) {
                            results.push(plugin);
                        }
                    } else if !is_hidden(&path) {
                        // Continue walking into non-bundle directories
                        stack.push(path);
                    }
                }
            }
        }

        Ok(results)
    }

    /// Read Info.plist from a bundle and extract name, identifier, version.
    fn read_plist(bundle_path: &Path) -> Option<ScannedPlugin> {
        let plist_path = bundle_path.join("Contents/Info.plist");

        if !plist_path.exists() {
            return None;
        }

        // Use the `plist` crate to parse the binary or XML plist.
        let dict: plist::Dictionary = plist::from_file(&plist_path).ok()?;

        let name = dict.get("CFBundleName")?.as_string()?.to_owned();
        let identifier = dict.get("CFBundleIdentifier")?.as_string()?.to_owned();
        let version = dict
            .get("CFBundleShortVersionString")
            .or_else(|| dict.get("CFBundleVersion"))
            .and_then(|v| v.as_string())
            .unwrap_or("0.0.0")
            .to_owned();

        let ext = bundle_path.extension().and_then(|s| s.to_str()).unwrap_or("");
        let format = match ext {
            "vst3" => PluginFormat::Vst3,
            "component" => PluginFormat::Au,
            "clap" => PluginFormat::Clap,
            _ => return None,
        };

        let unused_path = {
            let parent = bundle_path.parent()?;
            let unused_dir = parent.join(UNUSED_DIR_NAME);
            let unused_bundle = unused_dir.join(bundle_path.file_name()?);
            if unused_bundle.exists() {
                Some(unused_bundle.to_string_lossy().into_owned())
            } else {
                None
            }
        };

        Some(ScannedPlugin {
            info: PluginInfo {
                name,
                identifier,
                version,
                format,
                path: bundle_path.to_string_lossy().into_owned(),
            },
            unused_path,
        })
    }
}

/// Quick hidden-directory check.
fn is_hidden(path: &Path) -> bool {
    path.file_name()
        .and_then(|s| s.to_str())
        .map(|s| s.starts_with('.'))
        .unwrap_or(false)
}

// ---------------------------------------------------------------------------
// Error
// ---------------------------------------------------------------------------

use std::fmt;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum ScannerError {
    #[error("I/O error during scan: {0}")]
    Io(#[from] std::io::Error),

    #[error("Plist parse error: {0}")]
    Plist(#[from] plist::Error),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_scan_recursive_empty_dir() {
        let dir = std::env::temp_dir().join("pluginizer_scan_test");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();

        let plugins = Scanner::scan_recursive(&dir).unwrap();
        assert!(plugins.is_empty());

        std::fs::remove_dir_all(&dir).unwrap_or_default();
    }
}
