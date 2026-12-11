//! Renames and deletes a movie together with its subtitle and poster files.

use std::{
    fs,
    path::{Path, PathBuf},
};

/// Files that belong to a movie when they share its name, e.g. "Film.en.srt" or "Film.jpg".
const COMPANION_EXTS: &[&str] = &[
    "srt", "vtt", "ass", "ssa", "sub", "idx", "jpg", "jpeg", "png", "webp", "nfo",
];
const VIDEO_EXTS: &[&str] = &[
    "mp4", "m4v", "mov", "mkv", "avi", "webm", "ts", "m2ts", "mts", "wmv", "flv", "mpg", "mpeg",
];

fn ext_of(path: &Path) -> String {
    path.extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase()
}

fn stem_of(path: &Path) -> &str {
    path.file_stem().and_then(|s| s.to_str()).unwrap_or("")
}

/// Subtitle, poster and info files next to `video` that carry its name.
pub fn companions(video: &Path) -> Vec<PathBuf> {
    let (Some(dir), stem) = (video.parent(), stem_of(video)) else {
        return vec![];
    };
    let Ok(entries) = fs::read_dir(dir) else {
        return vec![];
    };
    let paths: Vec<PathBuf> = entries.flatten().map(|e| e.path()).collect();
    // "Film.2.en.srt" belongs to "Film.2.mkv", not to "Film.mkv".
    let longer_stems: Vec<&str> = paths
        .iter()
        .filter(|p| VIDEO_EXTS.contains(&ext_of(p).as_str()))
        .map(|p| stem_of(p))
        .filter(|s| s.len() > stem.len() && s.starts_with(&format!("{stem}.")))
        .collect();
    let mut found: Vec<PathBuf> = paths
        .iter()
        .filter(|p| p.as_path() != video && p.is_file())
        .filter(|p| COMPANION_EXTS.contains(&ext_of(p).as_str()))
        .filter(|p| {
            let name = p.file_name().and_then(|n| n.to_str()).unwrap_or("");
            name.starts_with(&format!("{stem}."))
                && !longer_stems
                    .iter()
                    .any(|s| name.starts_with(&format!("{s}.")))
        })
        .cloned()
        .collect();
    found.sort();
    found
}

/// Renames a movie file and its companions, keeping their extensions and language tags.
pub fn rename(video: &Path, new_name: &str) -> Result<PathBuf, String> {
    let new_name = new_name.trim();
    if new_name.is_empty() {
        return Err("The name can't be empty.".into());
    }
    if new_name.contains('/') || new_name.contains(':') || new_name.starts_with('.') {
        return Err("The name can't contain “/” or “:”, or start with a dot.".into());
    }
    let stem = stem_of(video);
    if new_name == stem {
        return Ok(video.to_path_buf());
    }
    let dir = video.parent().ok_or("The file has no folder.")?;
    let mut moves = vec![];
    for from in std::iter::once(video.to_path_buf()).chain(companions(video)) {
        let name = from.file_name().and_then(|n| n.to_str()).unwrap_or("");
        let to = dir.join(format!("{new_name}{}", &name[stem.len()..]));
        moves.push((from, to));
    }
    // A different spelling of the same name (only the case changed) is the same file on macOS.
    let same_file = new_name.eq_ignore_ascii_case(stem);
    if let Some((_, to)) = moves.iter().find(|(_, to)| to.exists() && !same_file) {
        return Err(format!(
            "There's already a file named “{}”.",
            to.file_name().unwrap().to_string_lossy()
        ));
    }
    for (i, (from, to)) in moves.iter().enumerate() {
        if let Err(e) = fs::rename(from, to) {
            // Put back what was already renamed so the movie isn't split up.
            for (from, to) in moves[..i].iter().rev() {
                let _ = fs::rename(to, from);
            }
            return Err(format!("Couldn't rename “{}”: {e}", from.display()));
        }
    }
    Ok(moves[0].1.clone())
}

/// Moves a movie and its companions to the Trash, so it can be put back.
pub fn trash(video: &Path) -> Result<(), String> {
    let mut all = vec![video.to_path_buf()];
    all.extend(companions(video));
    trash::delete_all(&all).map_err(|e| e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A new folder holding `files`. Tests run in parallel and the clock can read the same
    /// for two of them, so a counter keeps the names apart.
    fn folder(files: &[&str]) -> PathBuf {
        static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        let dir = std::env::temp_dir().join(format!(
            "moviestream-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        for f in files {
            fs::write(dir.join(f), b"x").unwrap();
        }
        dir
    }

    fn names(dir: &Path) -> Vec<String> {
        let mut v: Vec<String> = fs::read_dir(dir)
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        v.sort();
        v
    }

    #[test]
    fn renames_movie_with_its_subtitles_and_poster() {
        let dir = folder(&[
            "Film.mkv",
            "Film.en.srt",
            "Film.jpg",
            "Film.2.mkv",
            "Film.2.en.srt",
            "Other.srt",
        ]);
        let new = rename(&dir.join("Film.mkv"), "Film (2001)").unwrap();
        assert_eq!(new, dir.join("Film (2001).mkv"));
        assert_eq!(
            names(&dir),
            [
                "Film (2001).en.srt",
                "Film (2001).jpg",
                "Film (2001).mkv",
                "Film.2.en.srt",
                "Film.2.mkv",
                "Other.srt"
            ]
        );
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn refuses_to_overwrite() {
        let dir = folder(&["A.mkv", "B.mkv"]);
        assert!(rename(&dir.join("A.mkv"), "B").is_err());
        assert!(rename(&dir.join("A.mkv"), "a/b").is_err());
        assert_eq!(names(&dir), ["A.mkv", "B.mkv"]);
        fs::remove_dir_all(dir).unwrap();
    }
}
