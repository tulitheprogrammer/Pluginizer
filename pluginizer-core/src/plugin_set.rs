use serde::{Deserialize, Serialize};
use std::fs;
use std::path::PathBuf;
use thiserror::Error;

use crate::plugin_format::PluginFormat;
use crate::plugin_info::ScannedPlugin;
use crate::toggle::{self, plugin_is_enabled};

// ---------------------------------------------------------------------------
// PluginSetEntry
// ---------------------------------------------------------------------------

/// A single plugin's desired state within a profile.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PluginSetEntry {
    pub identifier: String,
    pub format: PluginFormat,
    pub path: String,
    /// `true` → the plugin should be enabled (at its original location);
    /// `false` → moved to the disabled directory.
    pub enabled: bool,
}

// ---------------------------------------------------------------------------
// PluginSet
// ---------------------------------------------------------------------------

/// A named profile that captures the desired enabled/disabled state for a
/// collection of plugins.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginSet {
    pub name: String,
    pub created_at: String, // ISO-8601
    pub updated_at: String, // ISO-8601
    pub entries: Vec<PluginSetEntry>,
}

// ---------------------------------------------------------------------------
// EntryChange / PluginSetDelta
// ---------------------------------------------------------------------------

/// A single entry's divergence between current disk state and a profile target.
#[derive(Debug, Clone)]
pub struct EntryChange {
    pub entry: PluginSetEntry,
    /// Whether the plugin is currently enabled on disk.
    pub current_enabled: bool,
    /// Desired state from the profile.
    pub target_enabled: bool,
}

impl EntryChange {
    pub fn will_toggle(&self) -> bool {
        self.current_enabled != self.target_enabled
    }
}

/// The set of changes needed to bring disk state into alignment with a profile.
#[derive(Debug, Clone)]
pub struct PluginSetDelta {
    pub profile: PluginSet,
    pub changes: Vec<EntryChange>,
}

impl PluginSetDelta {
    pub fn total_changes(&self) -> usize { self.changes.len() }

    pub fn enable_count(&self) -> usize {
        self.changes.iter().filter(|c| c.will_toggle() && c.target_enabled).count()
    }

    pub fn disable_count(&self) -> usize {
        self.changes.iter().filter(|c| c.will_toggle() && !c.target_enabled).count()
    }

    pub fn unchanged_count(&self) -> usize {
        self.profile.entries.len() - self.changes.len()
    }
}

// ---------------------------------------------------------------------------
// PluginSetManager
// ---------------------------------------------------------------------------

/// CRUD + delta + apply for named profile JSON files.
///
/// Profiles are stored as individual JSON files under a configurable directory.
/// Defaults to `~/Library/Application Support/Pluginizer/` on macOS/Linux,
/// and `%APPDATA%/Pluginizer/` on Windows.
pub struct PluginSetManager {
    storage_directory: PathBuf,
}

impl PluginSetManager {
    /// Create a manager backed by the given directory.
    ///
    /// If `dir` is `None`, uses the platform-appropriate default:
    /// - macOS/Linux: `$HOME/Library/Application Support/Pluginizer`
    /// -   Windows: `%APPDATA%/Pluginizer`
    pub fn new(dir: Option<PathBuf>) -> Self {
        let storage_directory = dir.unwrap_or_else(default_storage_dir);
        Self { storage_directory }
    }

    fn url_for(&self, name: &str) -> PathBuf {
        self.storage_directory.join(format!("{}.json", name))
    }

    // -----------------------------------------------------------------------
    // CRUD
    // -----------------------------------------------------------------------

    /// Save a profile to disk, creating the storage directory if needed.
    pub fn save(&self, profile: &PluginSet) -> Result<(), PluginSetError> {
        fs::create_dir_all(&self.storage_directory).map_err(|e| {
            PluginSetError::Io {
                context: "creating storage directory".into(),
                io: e,
            }
        })?;
        let now = iso_now();
        let saved = PluginSet {
            updated_at: now,
            ..profile.clone()
        };
        let data = serde_json::to_vec_pretty(&saved).map_err(PluginSetError::Serialization)?;
        fs::write(self.url_for(&profile.name), &data).map_err(|e| {
            PluginSetError::Io {
                context: format!("writing profile '{}'", profile.name),
                io: e,
            }
        })?;
        Ok(())
    }

    /// Load a named profile.
    pub fn load(&self, name: &str) -> Result<Option<PluginSet>, PluginSetError> {
        let path = self.url_for(name);
        if !path.exists() {
            return Ok(None);
        }
        let data = fs::read_to_string(&path).map_err(|e| PluginSetError::Io {
            context: format!("reading profile '{}'", name),
            io: e,
        })?;
        serde_json::from_str(&data).map(Some).map_err(PluginSetError::Serialization)
    }

    /// List all available profile names, sorted alphabetically.
    pub fn list_profiles(&self) -> Result<Vec<String>, PluginSetError> {
        if !self.storage_directory.exists() {
            return Ok(vec![]);
        }
        let mut names: Vec<String> = fs::read_dir(&self.storage_directory)
            .map_err(|e| PluginSetError::Io {
                context: "reading profile directory".into(),
                io: e,
            })?
            .flatten()
            .filter(|e| e.path().extension().map(|s| s == "json").unwrap_or(false))
            .filter_map(|e| e.path().file_stem().map(|s| s.to_string_lossy().into_owned()))
            .collect();
        names.sort();
        Ok(names)
    }

    /// Delete a named profile from disk.
    pub fn delete(&self, name: &str) -> Result<(), PluginSetError> {
        let path = self.url_for(name);
        if path.exists() {
            fs::remove_file(&path).map_err(|e| PluginSetError::Io {
                context: format!("deleting profile '{}'", name),
                io: e,
            })?;
        }
        Ok(())
    }

    // -----------------------------------------------------------------------
    // Delta
    // -----------------------------------------------------------------------

    /// Compute the delta between a profile (in memory) and current disk state.
    pub fn compute_delta(&self, profile: &PluginSet) -> Result<PluginSetDelta, PluginSetError> {
        let mut changes = Vec::new();

        for entry in &profile.entries {
            let path = std::path::Path::new(&entry.path);
            match plugin_is_enabled(path) {
                Some(current) => {
                    let change = EntryChange {
                        entry: entry.clone(),
                        current_enabled: current,
                        target_enabled: entry.enabled,
                    };
                    if change.will_toggle() {
                        changes.push(change);
                    }
                }
                None => {
                    // Bundle not found on disk -- skip silently (it may have been
                    // uninstalled since the profile was saved).
                    continue;
                }
            }
        }

        Ok(PluginSetDelta {
            profile: profile.clone(),
            changes,
        })
    }

    // -----------------------------------------------------------------------
    // Apply
    // -----------------------------------------------------------------------

    /// Apply a profile's desired states, toggling only entries whose current
    /// state differs from the profile.
    ///
    /// Does not bail on the first failure -- attempts every toggle and returns
    /// all errors at once.
    pub fn apply(&self, profile: &PluginSet) -> Result<(), PluginSetError> {
        let mut errors = Vec::new();

        for entry in &profile.entries {
            let path = std::path::Path::new(&entry.path);
            match plugin_is_enabled(path) {
                Some(current) if current != entry.enabled => {
                    if let Err(e) = toggle::toggle_plugin_state(path, entry.enabled) {
                        errors.push(PluginSetErrorEntry {
                            identifier: entry.identifier.clone(),
                            format: entry.format,
                            path: entry.path.clone(),
                            detail: e.to_string(),
                        });
                    }
                }
                Some(_) => {} // already matches
                None => {}    // not on disk
            }
        }

        if errors.is_empty() {
            Ok(())
        } else {
            Err(PluginSetError::PartialFailure(errors))
        }
    }

    /// Apply a profile by name (load + apply).
    pub fn apply_named(&self, name: &str) -> Result<(), PluginSetError> {
        match self.load(name)? {
            Some(profile) => self.apply(&profile),
            None => Err(PluginSetError::ProfileNotFound(name.to_owned())),
        }
    }

    /// Create a `PluginSet` from the current state of scanned plugins.
    pub fn create_profile(&self, name: &str, plugins: &[ScannedPlugin]) -> PluginSet {
        let now = iso_now();
        let entries = plugins
            .iter()
            .map(|p| PluginSetEntry {
                identifier: p.info.identifier.clone(),
                format: p.info.format,
                path: p.info.path.clone(),
                enabled: p.unused_path.is_none(),
            })
            .collect();

        PluginSet {
            name: name.to_owned(),
            created_at: now.clone(),
            updated_at: now,
            entries,
        }
    }
}

// ---------------------------------------------------------------------------
// Errors
// ---------------------------------------------------------------------------

/// Per-entry failure detail carried inside `PluginSetError::PartialFailure`.
#[derive(Debug, Error)]
#[error("Failed to toggle {identifier} ({format}) at {path}: {detail}")]
pub struct PluginSetErrorEntry {
    pub identifier: String,
    pub format: PluginFormat,
    pub path: String,
    pub detail: String,
}

#[derive(Debug, Error)]
pub enum PluginSetError {
    #[error("Profile '{0}' not found")]
    ProfileNotFound(String),

    #[error("I/O error while {context}: {io}")]
    Io {
        context: String,
        io: std::io::Error,
    },

    #[error("Serialization error: {0}")]
    Serialization(#[from] serde_json::Error),

    #[error("Failed to apply {0} plugin state(s)")]
    PartialFailure(Vec<PluginSetErrorEntry>),
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

fn default_storage_dir() -> PathBuf {
    #[cfg(target_os = "macos")]
    {
        dirs_home()
            .map(|h| h.join("Library/Application Support/Pluginizer"))
            .unwrap_or_else(|| PathBuf::from("/tmp/Pluginizer"))
    }
    #[cfg(target_os = "windows")]
    {
        std::env::var("APPDATA")
            .map(|a| PathBuf::from(a).join("Pluginizer"))
            .unwrap_or_else(|_| PathBuf::from("C:\\Pluginizer"))
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows")))]
    {
        dirs_home()
            .map(|h| h.join(".local/share/Pluginizer"))
            .unwrap_or_else(|| PathBuf::from("/tmp/Pluginizer"))
    }
}

fn dirs_home() -> Option<PathBuf> {
    std::env::var_os("HOME")
        .or_else(|| {
            #[cfg(target_os = "windows")]
            { std::env::var_os("USERPROFILE") }
            #[cfg(not(target_os = "windows"))]
            { None }
        })
        .map(PathBuf::from)
}

/// ISO-8601 timestamp string (second precision, UTC).
fn iso_now() -> String {
    // ponytail: avoid pulling in chrono for a single timestamp; format manually.
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default();
    let secs = now.as_secs();
    let days = secs / 86400;
    let time_secs = secs % 86400;
    let hours = time_secs / 3600;
    let minutes = (time_secs % 3600) / 60;
    let seconds = time_secs % 60;

    let (year, month, day) = civil_from_days(days as i64 + 719468);
    format!("{:04}-{:02}-{:02}T{:02}:{:02}:{:02}Z", year, month, day, hours, minutes, seconds)
}

/// Convert Rata Die days to (year, month, day).  Algorithm from Howard Hinnant.
fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z - 1;
    let era = (if z >= 0 { z } else { z - 146096 }) / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = if m <= 2 { y + 1 } else { y };
    (y, m as u32, d as u32)
}

#[cfg(test)]
mod tests {
    use super::*;

    // @lat: [[testing#Test Specifications#Core#PluginSet Save/Load Roundtrip]]
    #[test]
    fn test_save_and_load_roundtrip() {
        let dir = std::env::temp_dir().join("pluginizer_profile_test");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let mgr = PluginSetManager::new(Some(dir.clone()));
        let profile = PluginSet {
            name: "test".into(),
            created_at: "2024-01-01T00:00:00Z".into(),
            updated_at: "2024-01-01T00:00:00Z".into(),
            entries: vec![PluginSetEntry {
                identifier: "com.test.Plugin.vst3".into(),
                format: PluginFormat::Vst3,
                path: "/tmp/test.vst3".into(),
                enabled: true,
            }],
        };

        mgr.save(&profile).unwrap();
        let loaded = mgr.load("test").unwrap().expect("should exist");
        assert_eq!(loaded.name, "test");
        assert_eq!(loaded.entries.len(), 1);

        let names = mgr.list_profiles().unwrap();
        assert_eq!(names, vec!["test"]);

        mgr.delete("test").unwrap();
        assert!(mgr.load("test").unwrap().is_none());

        fs::remove_dir_all(&dir).unwrap_or_default();
    }

    // @lat: [[testing#Test Specifications#Core#PluginSet Create from Plugins]]
    #[test]
    fn test_create_profile_from_plugins() {
        let dir = std::env::temp_dir().join("pluginizer_create_test");
        let _ = fs::remove_dir_all(&dir);
        let mgr = PluginSetManager::new(Some(dir));

        let plugins = vec![
            ScannedPlugin {
                info: crate::plugin_info::PluginInfo {
                    name: "Test".into(),
                    identifier: "com.test.Test.vst3".into(),
                    version: "1.0".into(),
                    format: PluginFormat::Vst3,
                    path: "/tmp/test.vst3".into(),
                },
                unused_path: None,
            },
            ScannedPlugin {
                info: crate::plugin_info::PluginInfo {
                    name: "Disabled".into(),
                    identifier: "com.test.Disabled.au".into(),
                    version: "1.0".into(),
                    format: PluginFormat::Au,
                    path: "/tmp/disabled.component".into(),
                },
                unused_path: Some(toggle::disabled_path(std::path::Path::new("/tmp/disabled.component")).to_string_lossy().into_owned()),
            },
        ];

        let set = mgr.create_profile("my-profile", &plugins);
        assert_eq!(set.entries.len(), 2);
        assert!(set.entries[0].enabled);
        assert!(!set.entries[1].enabled);

        fs::remove_dir_all(&dir).unwrap_or_default();
    }
}
