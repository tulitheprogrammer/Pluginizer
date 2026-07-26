use std::collections::{HashMap, HashSet};
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;
use regex::Regex;

use crate::plugin_format::PluginFormat;
use crate::plugin_info::ScannedPlugin;

// ---------------------------------------------------------------------------
// Identifier helpers
// ---------------------------------------------------------------------------

const KNOWN_FORMAT_SUFFIXES: &[&str] = &[".vst3", ".vst", ".au", ".clap", ".component", ".aax"];

/// Strip a known format suffix from a bundle identifier, returning the root.
pub fn identifier_root(identifier: &str) -> String {
    for suffix in KNOWN_FORMAT_SUFFIXES {
        if identifier.ends_with(suffix) {
            return identifier[..identifier.len() - suffix.len()].to_owned();
        }
    }
    identifier.to_owned()
}

/// Strip parenthetical format hints from a display name for matching.
pub fn normalized_display_name(name: &str) -> String {
    static RE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r#"\s*\((?:VST3?|AU|CLAP|AAX|Component)\)\s*"#).unwrap()
    });
    RE.replace_all(name, "").trim().to_owned()
}

// ---------------------------------------------------------------------------
// PluginFamily
// ---------------------------------------------------------------------------

/// A logical plugin that may exist in one or more audio-plugin formats.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PluginFamily {
    pub name: String,
    pub identifier_root: String,
    pub variants: Vec<ScannedPlugin>,
}

impl PluginFamily {
    pub fn available_formats(&self) -> HashSet<PluginFormat> {
        self.variants.iter().map(|v| v.info.format).collect()
    }

    pub fn is_fully_enabled(&self) -> bool {
        self.variants.iter().all(|v| v.unused_path.is_none())
    }

    pub fn disabled_variants(&self) -> Vec<&ScannedPlugin> {
        self.variants.iter().filter(|v| v.unused_path.is_some()).collect()
    }

    pub fn enabled_variants(&self) -> Vec<&ScannedPlugin> {
        self.variants.iter().filter(|v| v.unused_path.is_none()).collect()
    }
}

// ---------------------------------------------------------------------------
// Registry resolver
// ---------------------------------------------------------------------------

/// Groups multi-format plugin variants into unified `PluginFamily` entities.
#[derive(Default)]
pub struct PluginRegistryResolver;

impl PluginRegistryResolver {
    pub fn new() -> Self {
        Self
    }

    /// Resolve a flat list of scanned plugins into grouped families.
    pub fn resolve(&self, plugins: Vec<ScannedPlugin>) -> Vec<PluginFamily> {
        let mut groups: HashMap<GroupKey, Vec<ScannedPlugin>> = HashMap::new();

        for plugin in plugins {
            let key = GroupKey {
                identifier_root: identifier_root(&plugin.info.identifier),
                normalized_name: normalized_display_name(&plugin.info.name),
            };
            groups.entry(key).or_default().push(plugin);
        }

        let mut families: Vec<PluginFamily> = groups
            .into_iter()
            .map(|(key, mut variants)| {
                variants.sort_by(|a, b| a.info.format.to_string().cmp(&b.info.format.to_string()));
                PluginFamily {
                    name: key.normalized_name,
                    identifier_root: key.identifier_root,
                    variants,
                }
            })
            .collect();

        families.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
        families
    }
}

#[derive(Hash, PartialEq, Eq, Clone)]
struct GroupKey {
    identifier_root: String,
    normalized_name: String,
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::plugin_format::PluginFormat;
    use crate::plugin_info::PluginInfo;

    fn make_plugin(name: &str, id: &str, format: PluginFormat) -> ScannedPlugin {
        ScannedPlugin {
            info: PluginInfo {
                name: name.into(),
                identifier: id.into(),
                version: "1.0.0".into(),
                format,
                path: format!("/test/{}.{}", name, format.extension()),
            },
            unused_path: None,
        }
    }

    // @lat: [[testing#Test Specifications#Core#Identifier Root Strips Suffix]]
    #[test]
    fn test_identifier_root_strips_suffix() {
        assert_eq!(identifier_root("com.valhalla.ValhallaRoom.vst3"), "com.valhalla.ValhallaRoom");
        assert_eq!(identifier_root("com.u-he.Diva.au"), "com.u-he.Diva");
    }

    // @lat: [[testing#Test Specifications#Core#Normalized Display Name]]
    #[test]
    fn test_normalized_display_name() {
        assert_eq!(normalized_display_name("ValhallaRoom (VST3)"), "ValhallaRoom");
        assert_eq!(normalized_display_name("Diva (AU)"), "Diva");
    }

    // @lat: [[testing#Test Specifications#Core#Registry Groups Multi-Format]]
    #[test]
    fn test_registry_groups_multi_format() {
        let plugins = vec![
            make_plugin("ValhallaRoom", "com.valhalla.ValhallaRoom.vst3", PluginFormat::Vst3),
            make_plugin("ValhallaRoom", "com.valhalla.ValhallaRoom.au", PluginFormat::Au),
        ];

        let families = PluginRegistryResolver::new().resolve(plugins);
        assert_eq!(families.len(), 1);
        assert_eq!(families[0].variants.len(), 2);
    }
}
