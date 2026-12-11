//! Starts and stops the moviestream server and collects its log.

use std::{
    collections::VecDeque,
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
    process::{Child, ChildStdin, Command, Stdio},
    sync::{Arc, Mutex},
    thread,
    time::{Duration, Instant},
};

const LOG_LINES: usize = 500;

/// The server's recent output, shared with the threads that read it.
#[derive(Clone, Default)]
pub struct Log(Arc<Mutex<VecDeque<String>>>);

impl Log {
    pub fn push(&self, line: impl Into<String>) {
        let mut lines = self.0.lock().unwrap();
        if lines.len() == LOG_LINES {
            lines.pop_front();
        }
        lines.push_back(line.into());
    }

    pub fn lines(&self) -> Vec<String> {
        self.0.lock().unwrap().iter().cloned().collect()
    }

    pub fn len(&self) -> usize {
        self.0.lock().unwrap().len()
    }
}

pub struct ServerProcess {
    child: Child,
    /// The server stops when this pipe closes, so it can't outlive the app even if the app crashes.
    _lifeline: Option<ChildStdin>,
}

impl ServerProcess {
    pub fn start(binary: &Path, folder: &Path, port: u16, log: &Log) -> Result<Self, String> {
        log.push(format!("Starting the server for {}", folder.display()));
        let mut command = Command::new(binary);
        command
            .arg("-port")
            .arg(port.to_string())
            .arg("-stop-with-stdin")
            .arg(folder)
            .env("PATH", search_path());
        let mut child = command
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| format!("Couldn't run {}: {e}", binary.display()))?;
        forward(child.stdout.take(), log.clone());
        forward(child.stderr.take(), log.clone());
        let lifeline = child.stdin.take();
        Ok(Self {
            child,
            _lifeline: lifeline,
        })
    }

    /// Says why the server stopped, if it has.
    pub fn exited(&mut self) -> Option<String> {
        match self.child.try_wait() {
            Ok(Some(status)) if status.success() => Some("The server stopped.".into()),
            Ok(Some(status)) => Some(format!("The server stopped unexpectedly ({status}).")),
            Ok(None) => None,
            Err(e) => Some(format!("Lost track of the server: {e}")),
        }
    }

    /// Asks the server to shut down cleanly (it stops Bonjour and any conversion),
    /// and forces it after a few seconds.
    pub fn stop(mut self) {
        if matches!(self.child.try_wait(), Ok(Some(_))) {
            return;
        }
        let _ = Command::new("kill")
            .arg("-INT")
            .arg(self.child.id().to_string())
            .status();
        let deadline = Instant::now() + Duration::from_secs(4);
        while Instant::now() < deadline {
            if matches!(self.child.try_wait(), Ok(Some(_))) {
                return;
            }
            thread::sleep(Duration::from_millis(50));
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn forward(stream: Option<impl Read + Send + 'static>, log: Log) {
    let Some(stream) = stream else { return };
    thread::spawn(move || {
        for line in BufReader::new(stream).lines().map_while(Result::ok) {
            log.push(strip_date(&line));
        }
    });
}

/// Go's logger starts lines with "2026/12/10 19:44:33 "; the date is noise here.
fn strip_date(line: &str) -> String {
    let b = line.as_bytes();
    if b.len() > 20 && b[4] == b'/' && b[7] == b'/' && b[10] == b' ' {
        line[11..].to_string()
    } else {
        line.to_string()
    }
}

/// Apps opened from Finder get a bare PATH; add Homebrew's folders so the server finds ffmpeg.
fn search_path() -> std::ffi::OsString {
    let mut dirs: Vec<PathBuf> = ["/opt/homebrew/bin", "/usr/local/bin"]
        .iter()
        .map(PathBuf::from)
        .collect();
    if let Some(path) = std::env::var_os("PATH") {
        dirs.extend(std::env::split_paths(&path));
    }
    std::env::join_paths(dirs).unwrap_or_default()
}

/// Finds the server program: next to this app, in the repo during development, or on PATH.
pub fn find_binary() -> Option<PathBuf> {
    if let Some(path) = std::env::var_os("MOVIESTREAM_SERVER") {
        return Some(PathBuf::from(path));
    }
    let mut candidates = vec![];
    if let Ok(exe) = std::env::current_exe()
        && let Some(dir) = exe.parent()
    {
        candidates.push(dir.join("moviestream"));
    }
    candidates.push(Path::new(env!("CARGO_MANIFEST_DIR")).join("../server/moviestream"));
    if let Some(paths) = std::env::var_os("PATH") {
        candidates.extend(std::env::split_paths(&paths).map(|dir| dir.join("moviestream")));
    }
    candidates.push(PathBuf::from("/opt/homebrew/bin/moviestream"));
    candidates.push(PathBuf::from("/usr/local/bin/moviestream"));
    candidates
        .into_iter()
        .find(|p| p.is_file())
        .map(|p| p.canonicalize().unwrap_or(p))
}

/// The address other devices on the network use, e.g. "http://192.168.1.20:8765".
pub fn lan_url(port: u16) -> Option<String> {
    // Connecting a UDP socket sends nothing; it only picks the outgoing interface.
    let socket = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    socket.connect("192.168.0.1:9").ok()?;
    let ip = socket.local_addr().ok()?.ip();
    (!ip.is_unspecified()).then(|| format!("http://{ip}:{port}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_go_log_dates() {
        assert_eq!(
            strip_date("2026/12/10 19:44:33 Library ready"),
            "19:44:33 Library ready"
        );
        assert_eq!(strip_date("plain line"), "plain line");
    }
}
