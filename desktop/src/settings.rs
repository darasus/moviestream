//! Remembers the movies folder and port between launches.

use serde::{Deserialize, Serialize};
use std::{fs, path::PathBuf};

#[derive(Clone, Serialize, Deserialize)]
pub struct Settings {
    pub folder: Option<PathBuf>,
    #[serde(default = "default_port")]
    pub port: u16,
    /// Check GitHub for a new version on launch and every few hours.
    #[serde(default = "yes")]
    pub auto_update: bool,
}

fn default_port() -> u16 {
    8765
}

fn yes() -> bool {
    true
}

impl Default for Settings {
    fn default() -> Self {
        Self {
            folder: None,
            port: default_port(),
            auto_update: true,
        }
    }
}

fn file() -> Option<PathBuf> {
    Some(
        dirs::config_dir()?
            .join("MovieStream")
            .join("settings.json"),
    )
}

/// Where versions before the rename to MovieStream kept their settings.
fn old_file() -> Option<PathBuf> {
    Some(
        dirs::config_dir()?
            .join("Movies Server")
            .join("settings.json"),
    )
}

impl Settings {
    pub fn load() -> Self {
        file()
            .and_then(|f| fs::read_to_string(f).ok())
            .or_else(|| old_file().and_then(|f| fs::read_to_string(f).ok()))
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    }

    pub fn save(&self) {
        let Some(f) = file() else { return };
        if let Some(dir) = f.parent() {
            let _ = fs::create_dir_all(dir);
        }
        if let Ok(json) = serde_json::to_string_pretty(self) {
            let _ = fs::write(f, json);
        }
    }
}
