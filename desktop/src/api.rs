//! Talks to the server this app started, over localhost.

use serde::Deserialize;

#[derive(Clone, Debug, Deserialize)]
pub struct Movie {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub year: Option<u32>,
    pub duration: f64,
    pub size: u64,
    pub status: Status,
    pub progress: f64,
    #[serde(default)]
    pub error: Option<String>,
    #[serde(rename = "thumbURL")]
    pub thumb_url: String,
    #[serde(default)]
    pub file: String,
    #[serde(default)]
    pub format: Option<String>,
    #[serde(default)]
    pub plan: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Ready,
    NeedsPrep,
    Queued,
    Preparing,
    Failed,
}

impl Movie {
    /// Whether Apple TV plays the original file without converting it.
    pub fn plays_as_is(&self) -> bool {
        self.plan.as_deref().unwrap_or("").is_empty()
    }
}

fn url(port: u16, path: &str) -> String {
    format!("http://127.0.0.1:{port}{path}")
}

fn get_json<T: for<'de> Deserialize<'de>>(port: u16, path: &str) -> Result<T, String> {
    let body = ureq::get(url(port, path))
        .call()
        .map_err(|e| e.to_string())?
        .body_mut()
        .read_to_string()
        .map_err(|e| e.to_string())?;
    serde_json::from_str(&body).map_err(|e| e.to_string())
}

pub fn movies(port: u16) -> Result<Vec<Movie>, String> {
    get_json(port, "/api/movies")
}

/// Makes the server look at the folder again right away (after renaming or deleting).
pub fn rescan(port: u16) -> Result<(), String> {
    ureq::post(url(port, "/api/rescan"))
        .send_empty()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

pub fn prepare(port: u16, id: &str) -> Result<(), String> {
    ureq::post(url(port, &format!("/api/movies/{id}/prepare")))
        .send_empty()
        .map(|_| ())
        .map_err(|e| e.to_string())
}

pub fn bytes(port: u16, path: &str) -> Result<Vec<u8>, String> {
    ureq::get(url(port, path))
        .call()
        .map_err(|e| e.to_string())?
        .body_mut()
        .with_config()
        .limit(20 * 1024 * 1024)
        .read_to_vec()
        .map_err(|e| e.to_string())
}
