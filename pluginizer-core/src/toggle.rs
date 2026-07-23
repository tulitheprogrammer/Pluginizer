use std::path::Path;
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

/// The `(Unused)` sibling directory name used to park disabled plugins.
pub const UNUSED_DIR_NAME: &str = "(Unused)";

/// Disables or re-enables a plugin bundle by moving it to/from an adjacent
/// `(Unused)` directory.
///
/// # Arguments
/// * `source_path` — Absolute filesystem path to the plugin bundle
///   (`.vst3`, `.component`, `.clap`, `.bundle`).
/// * `enable` — `false` → move *to* `(dir)/(Unused)/`; `true` → move *back from it*.
pub fn toggle_plugin_state(source_path: &Path, enable: bool) -> Result<(), ToggleError> {
    if crate::daw_monitor::is_any_daw_running() {
        return Err(ToggleError::DawIsRunning);
    }

    let parent = source_path
        .parent()
        .ok_or_else(|| ToggleError::InvalidBundle(source_path.to_string_lossy().into_owned()))?;

    let unused_dir = parent.join(UNUSED_DIR_NAME);

    if enable {
        // Re-enable: move from (dir)/(Unused)/bundle → original location
        let file_name = source_path
            .file_name()
            .ok_or_else(|| ToggleError::InvalidBundle(source_path.to_string_lossy().into_owned()))?;
        let move_from = unused_dir.join(file_name);

        if !move_from.exists() {
            return Err(ToggleError::PluginNotFound(source_path.to_string_lossy().into_owned()));
        }

        std::fs::rename(&move_from, source_path).map_err(|e| ToggleError::MoveFailed {
            source: move_from.to_string_lossy().into_owned(),
            destination: source_path.to_string_lossy().into_owned(),
            io: e,
        })
    } else {
        // Disable: move from original location → (dir)/(Unused)/bundle
        if !source_path.exists() {
            return Err(ToggleError::PluginNotFound(source_path.to_string_lossy().into_owned()));
        }

        std::fs::create_dir_all(&unused_dir).map_err(|e| ToggleError::MoveFailed {
            source: source_path.to_string_lossy().into_owned(),
            destination: unused_dir.to_string_lossy().into_owned(),
            io: e,
        })?;

        let file_name = source_path
            .file_name()
            .ok_or_else(|| ToggleError::InvalidBundle(source_path.to_string_lossy().into_owned()))?;
        let move_to = unused_dir.join(file_name);

        std::fs::rename(source_path, &move_to).map_err(|e| ToggleError::MoveFailed {
            source: source_path.to_string_lossy().into_owned(),
            destination: move_to.to_string_lossy().into_owned(),
            io: e,
        })
    }
}

/// Check whether a plugin bundle is currently enabled by probing for an
/// `(Unused)` sibling.
///
/// Returns `Some(true)` / `Some(false)`, or `None` if the bundle is not found
/// anywhere.
pub fn plugin_is_enabled(path: &Path) -> Option<bool> {
    if path.exists() {
        let unused = path.parent().unwrap().join(UNUSED_DIR_NAME)
            .join(path.file_name().unwrap());
        Some(!unused.exists())
    } else {
        let parent = path.parent().unwrap();
        let unused_dir = parent.join(UNUSED_DIR_NAME);
        let unused_path = unused_dir.join(path.file_name().unwrap());
        if unused_path.exists() {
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
        let unused = dir.join("(Unused)/TestPlugin.vst3");
        assert!(unused.exists());
        assert_eq!(plugin_is_enabled(&bundle), Some(false));

        // Enable
        toggle_plugin_state(&bundle, true).unwrap();
        assert!(bundle.exists());
        assert!(!unused.exists());
        assert_eq!(plugin_is_enabled(&bundle), Some(true));

        fs::remove_dir_all(&dir).unwrap_or_default();
    }
}
