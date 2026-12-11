//! Updates the app from GitHub Releases.
//!
//! The app checks shortly after launch and every six hours (unless that's turned off in the
//! app menu), downloads a newer release in the background, and swaps it in when the app quits
//! or when you click "Restart to Update".
//!
//! A download is installed only if its checksum matches the release's SHA256SUMS.txt, its
//! version is the one the release names, and it's signed by the same Apple developer team as
//! the running app, with the same bundle id. So only Developer ID-signed builds update
//! themselves: an ad hoc build has no team to compare a download against.

use std::{
    fs,
    io::{Read, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::Duration,
};

use serde::Deserialize;
use sha2::{Digest, Sha256};

pub const CURRENT: &str = env!("CARGO_PKG_VERSION");
pub const FIRST_CHECK: Duration = Duration::from_secs(10);
pub const CHECK_EVERY: Duration = Duration::from_secs(6 * 60 * 60);

const FEED: &str = "https://api.github.com/repos/darasus/moviestream/releases/latest";
const ASSET: &str = "Movies-Server-macOS.zip";
const SUMS: &str = "SHA256SUMS.txt";
const BUNDLE_ID: &str = "dev.moviestream.desktop";
const APP_NAME: &str = "Movies Server.app";

#[derive(Clone, Debug, PartialEq)]
pub enum State {
    /// Updates can't work in this copy of the app; the text says why.
    Disabled(String),
    Idle,
    Checking,
    UpToDate,
    Downloading {
        version: String,
    },
    /// Downloaded and checked; it's installed when the app quits or restarts.
    Ready {
        version: String,
        app: PathBuf,
    },
    Failed(String),
}

impl State {
    /// Whether a check can start now.
    pub fn can_check(&self) -> bool {
        matches!(self, State::Idle | State::UpToDate | State::Failed(_))
    }
}

/// The running app, when it can update itself.
#[derive(Clone, Debug)]
pub struct Installed {
    pub bundle: PathBuf,
    pub team: String,
}

/// Finds the running app bundle and its signing team, or says why updates can't work.
pub fn installed() -> Result<Installed, String> {
    if cfg!(debug_assertions) {
        return Err("this is a development build".into());
    }
    let exe = std::env::current_exe()
        .and_then(fs::canonicalize)
        .map_err(|e| e.to_string())?;
    // …/Movies Server.app/Contents/MacOS/movies-server
    let bundle = exe
        .ancestors()
        .nth(3)
        .filter(|p| p.extension().is_some_and(|e| e == "app"))
        .ok_or("the app isn't running from an app bundle")?
        .to_path_buf();
    // macOS runs a downloaded app that was never moved from a read-only random location.
    if bundle.to_string_lossy().contains("/AppTranslocation/") {
        return Err("move Movies Server to your Applications folder first".into());
    }
    let team = team_id(&bundle)
        .ok_or("this copy isn't signed with a Developer ID, so it can't verify downloads")?;
    Ok(Installed { bundle, team })
}

fn team_id(app: &Path) -> Option<String> {
    let out = Command::new("codesign")
        .args(["-dv", "--verbose=2"])
        .arg(app)
        .output()
        .ok()?;
    String::from_utf8_lossy(&out.stderr)
        .lines()
        .find_map(|line| line.strip_prefix("TeamIdentifier="))
        .filter(|team| *team != "not set")
        .map(str::to_string)
}

#[derive(Clone, Debug, Deserialize)]
struct GitHubRelease {
    tag_name: String,
    assets: Vec<Asset>,
}

#[derive(Clone, Debug, Deserialize)]
struct Asset {
    name: String,
    browser_download_url: String,
    size: u64,
}

#[derive(Clone, Debug)]
pub struct Release {
    pub version: String,
    app: Asset,
    sums: Asset,
}

/// `MOVIES_SERVER_UPDATE_FEED` points the app at another release feed, for testing.
/// Downloads still have to be signed by the same team.
fn feed() -> String {
    std::env::var("MOVIES_SERVER_UPDATE_FEED").unwrap_or_else(|_| FEED.into())
}

fn agent() -> ureq::Agent {
    ureq::Agent::config_builder()
        .timeout_connect(Some(Duration::from_secs(15)))
        .timeout_recv_response(Some(Duration::from_secs(30)))
        .user_agent(format!("MoviesServer/{CURRENT}"))
        .build()
        .new_agent()
}

/// Asks GitHub for the latest release. `None` means this build is already the newest.
pub fn check() -> Result<Option<Release>, String> {
    let body = agent()
        .get(feed())
        .header("Accept", "application/vnd.github+json")
        .call()
        .map_err(|e| format!("couldn't reach GitHub: {e}"))?
        .body_mut()
        .read_to_string()
        .map_err(|e| e.to_string())?;
    let release: GitHubRelease =
        serde_json::from_str(&body).map_err(|e| format!("unexpected reply from GitHub: {e}"))?;
    let version = release.tag_name.trim_start_matches('v').to_string();
    if !is_newer(&version, CURRENT) {
        return Ok(None);
    }
    let asset = |name: &str| {
        release
            .assets
            .iter()
            .find(|a| a.name == name)
            .cloned()
            .ok_or_else(|| format!("release {} has no {name}", release.tag_name))
    };
    Ok(Some(Release {
        version,
        app: asset(ASSET)?,
        sums: asset(SUMS)?,
    }))
}

fn parse_version(v: &str) -> Option<(u64, u64, u64)> {
    let mut parts = v.trim_start_matches('v').split(['.', '-', '+']);
    let mut next = || parts.next()?.parse().ok();
    Some((next()?, next()?, next()?))
}

pub fn is_newer(candidate: &str, current: &str) -> bool {
    match (parse_version(candidate), parse_version(current)) {
        (Some(a), Some(b)) => a > b,
        _ => false,
    }
}

fn expected_hash(sums: &str, name: &str) -> Option<String> {
    sums.lines().find_map(|line| {
        let (hash, file) = line.split_once(char::is_whitespace)?;
        // `sha256sum` marks binary mode with a leading `*`.
        (file.trim().trim_start_matches('*') == name).then(|| hash.to_lowercase())
    })
}

fn updates_dir() -> Result<PathBuf, String> {
    Ok(dirs::cache_dir()
        .ok_or("no cache folder")?
        .join("Movies Server")
        .join("updates"))
}

/// Downloads, unpacks and checks a release. Returns the new app, ready to install.
/// `progress` gets whole percentages as the download goes.
pub fn download(release: &Release, team: &str, progress: impl Fn(u8)) -> Result<PathBuf, String> {
    let dir = updates_dir()?;
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;

    let sums = agent()
        .get(&release.sums.browser_download_url)
        .call()
        .map_err(|e| format!("couldn't download {SUMS}: {e}"))?
        .body_mut()
        .read_to_string()
        .map_err(|e| e.to_string())?;
    let expected = expected_hash(&sums, ASSET).ok_or(format!("{SUMS} doesn't list {ASSET}"))?;

    let zip = dir.join(ASSET);
    let mut response = agent()
        .get(&release.app.browser_download_url)
        .call()
        .map_err(|e| format!("couldn't download the update: {e}"))?;
    let mut reader = response
        .body_mut()
        .with_config()
        .limit(release.app.size + 1)
        .reader();
    let mut file = fs::File::create(&zip).map_err(|e| e.to_string())?;
    let mut hasher = Sha256::new();
    let (mut done, mut reported) = (0u64, 0u8);
    let mut buf = vec![0; 256 * 1024];
    loop {
        let n = reader.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        file.write_all(&buf[..n]).map_err(|e| e.to_string())?;
        done += n as u64;
        let percent = (done * 100 / release.app.size.max(1)).min(100) as u8;
        if percent != reported {
            reported = percent;
            progress(percent);
        }
    }
    file.flush().map_err(|e| e.to_string())?;
    let actual = hex(&hasher.finalize());
    if actual != expected {
        return Err("the download doesn't match the release's checksum".into());
    }

    let unpacked = dir.join("unpacked");
    run(Command::new("ditto")
        .args(["-x", "-k"])
        .arg(&zip)
        .arg(&unpacked))
    .map_err(|e| format!("couldn't unpack the update: {e}"))?;
    let _ = fs::remove_file(&zip);
    let app = unpacked.join(APP_NAME);
    verify(&app, team, &release.version)?;
    Ok(app)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

/// Checks that `app` is signed by `team` as this app, intact, and is `version`.
pub fn verify(app: &Path, team: &str, version: &str) -> Result<(), String> {
    let requirement = format!(
        "=anchor apple generic and identifier \"{BUNDLE_ID}\" \
         and certificate leaf[subject.OU] = \"{team}\""
    );
    run(Command::new("codesign")
        .args(["--verify", "--deep", "--strict", "-R"])
        .arg(requirement)
        .arg(app))
    .map_err(|e| format!("the update isn't signed by the same developer: {e}"))?;
    let found = bundle_version(app)?;
    if found != version {
        return Err(format!(
            "the update says it's version {found}, not {version}"
        ));
    }
    Ok(())
}

fn bundle_version(app: &Path) -> Result<String, String> {
    let out = Command::new("plutil")
        .args(["-extract", "CFBundleShortVersionString", "raw"])
        .arg(app.join("Contents/Info.plist"))
        .output()
        .map_err(|e| e.to_string())?;
    if !out.status.success() {
        return Err("the update has no version".into());
    }
    Ok(String::from_utf8_lossy(&out.stdout).trim().to_string())
}

/// Replaces the app at `bundle` with `new_app`. If any step fails, the old app stays.
pub fn install(new_app: &Path, bundle: &Path) -> Result<(), String> {
    let parent = bundle.parent().ok_or("the app has no folder")?;
    let staging = parent.join(".Movies Server (update).app");
    let old = parent.join(".Movies Server (old).app");
    let _ = fs::remove_dir_all(&staging);
    let _ = fs::remove_dir_all(&old);
    // Copy first: the download may be on another disk, and a half-copied app must not replace
    // the working one.
    run(Command::new("ditto").arg(new_app).arg(&staging)).map_err(|e| {
        let _ = fs::remove_dir_all(&staging);
        format!("couldn't write to {}: {e}", parent.display())
    })?;
    if let Err(e) = fs::rename(bundle, &old) {
        let _ = fs::remove_dir_all(&staging);
        return Err(format!("couldn't move the old version aside: {e}"));
    }
    if let Err(e) = fs::rename(&staging, bundle) {
        let _ = fs::rename(&old, bundle);
        let _ = fs::remove_dir_all(&staging);
        return Err(format!("couldn't put the new version in place: {e}"));
    }
    let _ = fs::remove_dir_all(&old);
    if let Ok(dir) = updates_dir() {
        let _ = fs::remove_dir_all(dir);
    }
    Ok(())
}

/// Opens `bundle` again once this process has exited.
pub fn relaunch_after_exit(bundle: &Path) {
    let _ = Command::new("/bin/sh")
        .arg("-c")
        .arg(r#"while kill -0 "$0" 2>/dev/null; do sleep 0.2; done; exec open "$1""#)
        .arg(std::process::id().to_string())
        .arg(bundle)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn();
}

fn run(command: &mut Command) -> Result<(), String> {
    let out = command.output().map_err(|e| e.to_string())?;
    if out.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compares_versions() {
        assert!(is_newer("0.2.0", "0.1.0"));
        assert!(is_newer("v0.10.0", "0.9.3"));
        assert!(is_newer("1.0.0", "0.99.99"));
        assert!(!is_newer("0.1.0", "0.1.0"));
        assert!(!is_newer("0.1.0", "0.2.0"));
        assert!(!is_newer("nonsense", "0.1.0"));
    }

    #[test]
    fn reads_checksums() {
        let sums = "abc123  moviestream-linux-amd64.tar.gz\nDEF456 *Movies-Server-macOS.zip\n";
        assert_eq!(expected_hash(sums, ASSET).as_deref(), Some("def456"));
        assert_eq!(expected_hash(sums, "missing.zip"), None);
    }

    fn fake_app(dir: &Path, version: &str) -> PathBuf {
        let app = dir.join(APP_NAME);
        fs::create_dir_all(app.join("Contents")).unwrap();
        fs::write(app.join("Contents/version"), version).unwrap();
        app
    }

    #[test]
    fn install_swaps_the_app() {
        let root = std::env::temp_dir().join(format!("movies-install-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let current = fake_app(&root.join("Applications"), "old");
        let new = fake_app(&root.join("download"), "new");
        install(&new, &current).unwrap();
        assert_eq!(
            fs::read_to_string(current.join("Contents/version")).unwrap(),
            "new"
        );
        let leftovers: Vec<_> = fs::read_dir(root.join("Applications")).unwrap().collect();
        assert_eq!(leftovers.len(), 1, "only the app is left in its folder");
        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn rejects_unsigned_downloads() {
        let root = std::env::temp_dir().join(format!("movies-verify-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let app = fake_app(&root, "0.2.0");
        assert!(team_id(&app).is_none());
        assert!(verify(&app, "ABCDE12345", "0.2.0").is_err());
        fs::remove_dir_all(&root).unwrap();
    }
}
