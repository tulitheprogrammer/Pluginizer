use std::path::PathBuf;
use std::env;

/// Standard audio-plugin search paths, abstracted per platform.
///
/// # macOS
///   - `/Library/Audio/Plug-Ins/VST3`           (system-wide)
///   - `~/Library/Audio/Plug-Ins/VST3`           (user)
///   - `/Library/Audio/Plug-Ins/Components`      (system-wide AU)
///   - `~/Library/Audio/Plug-Ins/Components`     (user AU)
///   - `/Library/Audio/Plug-Ins/CLAP`            (system-wide CLAP)
///   - `~/Library/Audio/Plug-Ins/CLAP`           (user CLAP)
///
/// # Windows
///   - `%COMMONPROGRAMFILES%\VST3`               (C:\Program Files\Common Files\VST3)
///   - `%APPDATA%\VST3`                          (user)
///   - `%PROGRAMFILES%\VSTPlugIns`               (common convention)
///
/// # Linux
///   - `/usr/lib/vst3`
///   - `~/.vst3`
///   - `/usr/local/lib/vst3`
pub struct PluginPath;

impl PluginPath {
    /// All standard plugin search directories in scan order.
    pub fn discover_directories() -> Vec<PathBuf> {
        let mut dirs = Vec::new();

        #[cfg(target_os = "macos")]
        {
            let system = PathBuf::from("/Library/Audio/Plug-Ins");
            let home_lib = dirs_home()
                .map(|h| h.join("Library/Audio/Plug-Ins"));

            dirs.push(system.join("VST3"));
            if let Some(ref u) = home_lib { dirs.push(u.join("VST3")); }

            dirs.push(system.join("Components"));
            if let Some(ref u) = home_lib { dirs.push(u.join("Components")); }

            dirs.push(system.join("CLAP"));
            if let Some(ref u) = home_lib { dirs.push(u.join("CLAP")); }
        }

        #[cfg(target_os = "windows")]
        {
            // CommonFiles → C:\Program Files\Common Files
            if let Ok(cpf) = env::var("COMMONPROGRAMFILES") {
                dirs.push(PathBuf::from(cpf).join("VST3"));
            }
            // Roaming AppData
            if let Ok(appdata) = env::var("APPDATA") {
                dirs.push(PathBuf::from(appdata).join("VST3"));
            }
            // ProgramFiles
            if let Ok(pf) = env::var("PROGRAMFILES") {
                dirs.push(PathBuf::from(pf).join("VSTPlugIns"));
            }
            if let Ok(pf86) = env::var("PROGRAMFILES(X86)") {
                let candidate = PathBuf::from(pf86).join("VSTPlugIns");
                if !dirs.contains(&candidate) {
                    dirs.push(candidate);
                }
            }
        }

        #[cfg(target_os = "linux")]
        {
            dirs.push(PathBuf::from("/usr/lib/vst3"));
            dirs.push(PathBuf::from("/usr/local/lib/vst3"));
            if let Some(home) = dirs_home() {
                dirs.push(home.join(".vst3"));
                dirs.push(home.join(".clap"));
                dirs.push(home.join(".vst"));
            }
        }

        dirs
    }
}

/// Cross-platform home directory resolution.
fn dirs_home() -> Option<PathBuf> {
    env::var_os("HOME")
        .or_else(|| {
            #[cfg(target_os = "windows")]
            {
                env::var_os("USERPROFILE")
            }
            #[cfg(not(target_os = "windows"))]
            {
                None
            }
        })
        .map(PathBuf::from)
}

#[cfg(test)]
mod tests {
    use super::*;

    // @lat: [[testing#Test Specifications#Core#PluginPath Returns Non-Empty]]
    #[test]
    fn discover_returns_non_empty_list() {
        let dirs = PluginPath::discover_directories();
        assert!(!dirs.is_empty(), "expected at least one search directory");
    }

    // @lat: [[testing#Test Specifications#Core#PluginPath Contains Expected Format Dirs]]
    #[test]
    fn discover_contains_expected_format_subdirectories() {
        let dirs = PluginPath::discover_directories();
        #[cfg(target_os = "macos")]
        {
            assert!(dirs.iter().any(|d| d.ends_with("VST3")));
            assert!(dirs.iter().any(|d| d.ends_with("Components")));
            assert!(dirs.iter().any(|d| d.ends_with("CLAP")));
        }
        #[cfg(target_os = "windows")]
        {
            assert!(dirs.iter().any(|d| d.to_string_lossy().contains("VST3")));
        }
    }
}
