use serde::{Deserialize, Serialize};
use std::fmt;

/// Audio-plugin format.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum PluginFormat {
    Vst3,
    Au,
    Clap,
    /// Proprietary Waves `.bundle` (no standard Info.plist).
    Waves,
}

impl PluginFormat {
    /// File extension expected for this format (without the leading dot).
    pub const fn extension(&self) -> &'static str {
        match self {
            Self::Vst3 => "vst3",
            Self::Au => "component",
            Self::Clap => "clap",
            Self::Waves => "bundle",
        }
    }
}

impl fmt::Display for PluginFormat {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Vst3 => write!(f, "VST3"),
            Self::Au => write!(f, "AU"),
            Self::Clap => write!(f, "CLAP"),
            Self::Waves => write!(f, "Waves"),
        }
    }
}
