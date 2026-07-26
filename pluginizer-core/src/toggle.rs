use std::path::{Path, PathBuf};
use thiserror::Error;

/// Errors that can occur during toggle operations.
#[derive(Debug, Error)]
pub enum ToggleError {
    #[error("A DAW is currently running. Please close it before toggling plugin state.")]
    DawIsRunning,

    #[error("Plugin not found at {0}")]
    PluginNotFound(String),

    #[error("Failed to move from {source} to {destination}: {io}")]
    MoveFailed {
        source: String,
        destination: String,
        io: std::io::Error,
    },

    #[error("Not a valid plugin bundle at {0}")]
    InvalidBundle(String),
}

/// Legacy constant — the model still uses this name for the `unused_path` field.
pub const UNUSED_DIR_NAME: &str = "(Unused)";

/// Platform-appropriate root for the disabled-plugins directory.
///
/// macOS:   `$HOME/Library/Application Support/Pluginizer/Disabled/`
/// Linux:   `$HOME/.local/share/Pluginizer/Disabled/`
/// Windows: `%APPDATA%/Pluginizer/Disabled/`
/// Fallback: `/tmp/PluginizerDisabled/`
pub fn disabled_dir() -> PathBuf {
    #[cfg(target_os = "macos")]
    {
        if let Some(home) = std::env::var_os("HOME") {
            let mut p = PathBuf::from(home);
            p.push("Library/Application Support/Pluginizer/Disabled");
            return p;
        }
    }
    #[cfg(target_os = "linux")]
    {
        if let Some(home) = std::env::var_os("HOME") {
            let mut p = PathBuf::from(home);
            p.push(".local/share/Pluginizer/Disabled");
            return p;
        }
    }
    #[cfg(target_os = "windows")]
    {
        if let Some(appdata) = std::env::var_os("APPDATA") {
            let mut p = PathBuf::from(appdata);
            p.push("Pluginizer/Disabled");
            return p;
        }
    }
    PathBuf::from("/tmp/PluginizerDisabled")
}

/// Mirror an absolute plugin path under the disabled directory.
///
/// `/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
///   → `disabled_dir()/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
// @lat: [[toggle#disabled_path / disabledPath]]
pub fn disabled_path(source_path: &Path) -> PathBuf {
    let abs = if source_path.is_absolute() {
        // Strip the leading `/` (or drive letter on Windows).
        source_path
            .components()
            .skip(1)
            .collect::<PathBuf>()
    } else {
        source_path.to_path_buf()
    };
    disabled_dir().join(&abs)
}

/// Disables or re-enables a plugin bundle by moving it to/from the centralized
/// `Pluginizer/Disabled/` directory.
///
/// # Arguments
/// * `source_path` — Absolute filesystem path to the plugin bundle
///   (`.vst3`, `.component`, `.clap`, `.bundle`).
/// * `enable` — `false` → move *to* the disabled directory; `true` → move *back from it*.
pub fn toggle_plugin_state(source_path: &Path, enable: bool) -> Result<(), ToggleError> {
    if crate::daw_monitor::is_any_daw_running() {
        return Err(ToggleError::DawIsRunning);
    }

    if enable {
        // Re-enable: move from disabled directory → original location
        let move_from = disabled_path(source_path);

        if !move_from.exists() {
            return Err(ToggleError::PluginNotFound(
                source_path.to_string_lossy().into_owned(),
            ));
        }

        // Recreate the original parent directory if it was removed
        if let Some(parent) = source_path.parent() {
            std::fs::create_dir_all(parent).map_err(|e| ToggleError::MoveFailed {
                source: move_from.to_string_lossy().into_owned(),
                destination: source_path.to_string_lossy().into_owned(),
                io: e,
            })?;
        }

        std::fs::rename(&move_from, source_path).map_err(|e| ToggleError::MoveFailed {
            source: move_from.to_string_lossy().into_owned(),
            destination: source_path.to_string_lossy().into_owned(),
            io: e,
        })
    } else {
        // Disable: move from original location → disabled directory
        if !source_path.exists() {
            return Err(ToggleError::PluginNotFound(
                source_path.to_string_lossy().into_owned(),
            ));
        }

        let move_to = disabled_path(source_path);

        if let Some(parent) = move_to.parent() {
            std::fs::create_dir_all(parent).map_err(|e| ToggleError::MoveFailed {
                source: source_path.to_string_lossy().into_owned(),
                destination: move_to.to_string_lossy().into_owned(),
                io: e,
            })?;
        }

        std::fs::rename(source_path, &move_to).map_err(|e| ToggleError::MoveFailed {
            source: source_path.to_string_lossy().into_owned(),
            destination: move_to.to_string_lossy().into_owned(),
            io: e,
        })
    }
}

/// Reconstruct the original plugin path from a path inside the disabled
/// directory.
///
/// `disabled_dir()/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
///   → `/Library/Audio/Plug-Ins/VST3/ValhallaRoom.vst3`
pub fn revert_disabled_path(path: &Path) -> PathBuf {
    // disabled_path is already inside disabled_dir().  We need to prepend
    // a `/` to get back the original absolute path.
    let mut original = PathBuf::from("/");
    // Walk every component after the disabled_dir() prefix.
    // The disabled path structure is: disabled_dir() / Library / Audio / ...
    // We just need to add a leading / to make it absolute again.
    if let Ok(relative) = path.strip_prefix(disabled_dir()) {
        for component in relative.components() {
            original.push(component.as_os_str());
        }
    } else {
        // Fallback — just return the input unchanged.
        return path.to_path_buf();
    }
    original
}

/// Check whether a plugin bundle is currently enabled.
///
/// Returns `Some(true)` / `Some(false)`, or `None` if the bundle is not found
/// anywhere.
pub fn plugin_is_enabled(path: &Path) -> Option<bool> {
    if path.exists() {
        Some(true)
    } else {
        let disabled = disabled_path(path);
        if disabled.exists() {
            Some(false)
        } else {
            None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    // @lat: [[testing#Test Specifications#Core#Toggle Roundtrip]]
    #[test]
    fn test_enable_disable_roundtrip() {
        let dir = std::env::temp_dir().join("pluginizer_toggle_test");
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();

        let bundle = dir.join("TestPlugin.vst3");
        fs::write(&bundle, "dummy").unwrap();

        // Disable
        toggle_plugin_state(&bundle, false).unwrap();
        assert!(!bundle.exists());
        assert!(!dir.join("(Unused)/TestPlugin.vst3").exists());
        assert!(!dir.join("(Unused)").exists());
        // Plugin should be in the disabled directory
        assert!(disabled_path(&bundle).exists());
        assert_eq!(plugin_is_enabled(&bundle), Some(false));

        // Enable
        toggle_plugin_state(&bundle, true).unwrap();
        assert!(bundle.exists());
        assert!(!disabled_path(&bundle).exists());
        assert_eq!(plugin_is_enabled(&bundle), Some(true));

        fs::remove_dir_all(&dir).unwrap_or_default();
    }
}
