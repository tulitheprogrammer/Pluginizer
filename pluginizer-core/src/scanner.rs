use std::path::{Path, PathBuf};
use std::collections::HashSet;

use crate::plugin_format::PluginFormat;
use crate::plugin_info::{PluginInfo, ScannedPlugin};
use crate::plugin_path::PluginPath;
use crate::toggle;
use crate::vendor_bundle::WavesBundleHandler;



/// Recursive scanner that walks plugin directories, reads Info.plist files,
/// and emits `ScannedPlugin` items.
pub struct Scanner;

impl Scanner {
    /// Perform a full scan of all standard directories and known vendor paths.
    ///
    /// Returns deduplicated (by absolute path) `ScannedPlugin` entries, with
    /// Waves bundles and disabled-directory plugins appended at the end.
    // @lat: [[scanning#Full Scan Flow]]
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

        // Also scan the disabled directory so toggled-off plugins still
        // appear in the list.  Paths are remapped to the original location.
        Self::scan_disabled_and_remap(&mut all, &mut seen)?;

        // Waves bundles
        for plugin in WavesBundleHandler::scan() {
            let abs = &plugin.info.path;
            if seen.insert(abs.clone()) {
                all.push(plugin);
            }
        }

        Ok(all)
    }

    /// Walk the centralized disabled directory, remapping each discovered
    /// bundle's path back to its original location.
    // @lat: [[scanning#Disabled-Directory Walk]]
    fn scan_disabled_and_remap(
        all: &mut Vec<ScannedPlugin>,
        seen: &mut HashSet<String>,
    ) -> Result<(), ScannerError> {
        let disabled_root = toggle::disabled_dir();
        if !disabled_root.exists() {
            return Ok(());
        }

        for plugin in Self::scan_recursive(&disabled_root)? {
            // The disabled path mirrors the original but rooted at disabled_dir
            // and without the leading /.  Reconstruct the original.
            let original = toggle::revert_disabled_path(std::path::Path::new(&plugin.info.path));

            let remapped = ScannedPlugin {
                info: crate::plugin_info::PluginInfo {
                    path: original.to_string_lossy().into_owned(),
                    ..plugin.info
                },
                unused_path: Some(plugin.info.path),  // disabled path
                thumbnail_path: plugin.thumbnail_path,
            };

            let abs = remapped.info.path.clone();
            if seen.insert(abs) {
                all.push(remapped);
            }
        }

        Ok(())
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
    // @lat: [[thumbnails#Thumbnail Selection]]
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

        // Probe for a disabled copy in the centralized Pluginizer/Disabled/ directory.
        let disabled = toggle::disabled_path(bundle_path);
        let unused_path = if disabled.exists() {
            Some(disabled.to_string_lossy().into_owned())
        } else {
            None
        };

        // Look for a thumbnail image inside the bundle's Resources/.
        let thumbnail_path = Self::find_thumbnail(bundle_path);

        Some(ScannedPlugin {
            info: PluginInfo {
                name,
                identifier,
                version,
                format,
                path: bundle_path.to_string_lossy().into_owned(),
            },
            unused_path,
            thumbnail_path,
        })
    }

    /// Search a bundle's Resources/ directory for a suitable thumbnail image.
    ///
    /// Image types: PNG and JPEG (common VST3/AU bundle formats).
    ///
    /// Priority:
    /// 1. `snapshot@2x.png` or `snapshot@2x.jpg` — highest-res, common in modern VST3
    /// 2. `snapshot.png` / `snapshot.jpg`
    /// 3. Any file whose stem contains "snapshot" (case-insensitive)
    /// 4. `icon.png` / `icon.jpg` (case-insensitive)
    /// 5. Largest image ≥ 16 KB (avoids tiny toolbar icons)
    /// 6. Largest image overall (no minimum size)
    fn find_thumbnail(bundle_path: &Path) -> Option<String> {
        let resources = bundle_path.join("Contents/Resources");
        if !resources.is_dir() {
            return None;
        }

        let entries: Vec<PathBuf> = std::fs::read_dir(&resources).ok()?
            .filter_map(|e| e.ok())
            .map(|e| e.path())
            .filter(|p| p.is_file())
            .collect();

        // Collect all image files (PNG + JPEG)
        let images: Vec<&PathBuf> = entries.iter()
            .filter(|p| {
                p.extension().and_then(|e| e.to_str())
                    .map(|e| e.eq_ignore_ascii_case("png") || e.eq_ignore_ascii_case("jpg") || e.eq_ignore_ascii_case("jpeg"))
                    .unwrap_or(false)
            })
            .collect();

        if images.is_empty() {
            return None;
        }

        // Helper: check stem predicate + valid image extension
        let is_image_matching = |p: &Path, stem_pred: fn(&str) -> bool| -> bool {
            let name = p.file_stem().and_then(|s| s.to_str()).unwrap_or("");
            let ext = p.extension().and_then(|s| s.to_str()).unwrap_or("");
            stem_pred(name)
                && (ext.eq_ignore_ascii_case("png")
                    || ext.eq_ignore_ascii_case("jpg")
                    || ext.eq_ignore_ascii_case("jpeg"))
        };

        // Priority 1: snapshot@2x
        if let Some(p) = images.iter().find(|p| {
            is_image_matching(p, |name| name.eq_ignore_ascii_case("snapshot@2x"))
        }) {
            return p.to_str().map(String::from);
        }

        // Priority 2: snapshot (standard)
        if let Some(p) = images.iter().find(|p| {
            is_image_matching(p, |name| name.eq_ignore_ascii_case("snapshot"))
        }) {
            return p.to_str().map(String::from);
        }

        // Priority 3: *snapshot* (contains "snapshot")
        if let Some(p) = images.iter().find(|p| {
            is_image_matching(p, |name| name.to_lowercase().contains("snapshot"))
        }) {
            return p.to_str().map(String::from);
        }

        // Priority 4: icon
        if let Some(p) = images.iter().find(|p| {
            is_image_matching(p, |name| name.eq_ignore_ascii_case("icon"))
        }) {
            return p.to_str().map(String::from);
        }

        // Priority 5: Largest image ≥ 16 KB
        const MIN_THUMB_BYTES: u64 = 16_384;
        let big_images: Vec<_> = images.iter()
            .filter(|p| std::fs::metadata(p).ok().map(|m| m.len()).unwrap_or(0) >= MIN_THUMB_BYTES)
            .collect();
        if !big_images.is_empty() {
            let largest = big_images.iter()
                .max_by_key(|p| std::fs::metadata(p).ok().map(|m| m.len()).unwrap_or(0));
            if let Some(p) = largest {
                return p.to_str().map(String::from);
            }
        }

        // Priority 6: Largest image (any size)
        let largest = images.iter()
            .max_by_key(|p| std::fs::metadata(p).ok().map(|m| m.len()).unwrap_or(0));
        if let Some(p) = largest {
            return p.to_str().map(String::from);
        }

        None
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

    // @lat: [[testing#Test Specifications#Core#Scan Recursive Empty Dir]]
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
