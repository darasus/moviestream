//! Talks to the server this app started, over localhost.

use serde::Deserialize;

#[derive(Clone, Debug, Deserialize)]
pub struct Movie {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub year: Option<u32>,
    pub duration: f64,
    #[serde(rename = "thumbURL")]
    pub thumb_url: String,
    #[serde(default)]
    pub file: String,
    /// Unix seconds the file appeared.
    #[serde(default)]
    pub added: i64,
    /// "ready" once it plays; before that the server is converting it.
    #[serde(default)]
    pub status: String,
    /// How far converting has got, from 0 to 1.
    #[serde(default)]
    pub progress: f64,
    #[serde(default, rename = "streamURL")]
    pub stream_url: String,
    /// A page that plays the movie's YouTube trailer, if TMDB has one.
    #[serde(default, rename = "trailerURL")]
    pub trailer_url: Option<String>,

    // From TMDB, when the server found the movie.
    #[serde(default)]
    pub overview: Option<String>,
    #[serde(default)]
    pub tagline: Option<String>,
    #[serde(default)]
    pub genres: Vec<String>,
    #[serde(default)]
    pub rating: Option<f64>,
    #[serde(default, rename = "posterURL")]
    pub poster_url: Option<String>,
    #[serde(default, rename = "backdropURL")]
    pub backdrop_url: Option<String>,

    // Where someone stopped watching, on any Apple TV.
    #[serde(default)]
    pub position: Option<f64>,
    #[serde(default)]
    pub watched: bool,
    /// Unix seconds of the last playback.
    #[serde(default, rename = "watchedAt")]
    pub watched_at: Option<i64>,
}

impl Movie {
    /// Seconds into the movie where someone stopped, if they're partway through.
    pub fn resume_at(&self) -> Option<f64> {
        self.position.filter(|p| *p > 0.0)
    }

    /// How far through the movie someone is, from 0 to 1, if they're partway through.
    pub fn watched_fraction(&self) -> Option<f32> {
        let at = self.resume_at()?;
        (self.duration > 0.0).then(|| (at / self.duration).clamp(0.0, 1.0) as f32)
    }

    pub fn playable(&self) -> bool {
        self.status == "ready"
    }

    /// The tall picture: TMDB's poster, or else a frame from the video.
    pub fn poster(&self) -> &str {
        self.poster_url.as_deref().unwrap_or(&self.thumb_url)
    }

    /// The wide picture: TMDB's backdrop, or else a frame from the video.
    pub fn backdrop(&self) -> &str {
        self.backdrop_url.as_deref().unwrap_or(&self.thumb_url)
    }
}

pub fn url(port: u16, path: &str) -> String {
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

/// Marks a movie as watched, or (with `false`) forgets that it was and where it stopped.
pub fn set_watched(port: u16, id: &str, watched: bool) -> Result<(), String> {
    let path = format!("/api/movies/{id}/progress");
    let result = if watched {
        ureq::put(url(port, &path))
            .header("Content-Type", "application/json")
            .send(r#"{"watched": true}"#)
    } else {
        ureq::delete(url(port, &path)).call()
    };
    result.map(|_| ()).map_err(|e| e.to_string())
}

/// Tells the server where playback is (at the very end, that the movie was watched).
pub fn save_progress(port: u16, id: &str, position: f64, duration: f64) -> Result<(), String> {
    ureq::put(url(port, &format!("/api/movies/{id}/progress")))
        .header("Content-Type", "application/json")
        .send(format!(
            r#"{{"position": {position}, "duration": {duration}}}"#
        ))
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
