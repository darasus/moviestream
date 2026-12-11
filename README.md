# Movies: a minimal Plex alternative for your home network

[![Build](https://github.com/darasus/moviestream/actions/workflows/build.yml/badge.svg)](https://github.com/darasus/moviestream/actions/workflows/build.yml)

Three parts:

- **`server/`**: a small Go program that runs on your Mac and serves a folder of movies.
- **`tvos/`**: an Apple TV app (SwiftUI) that finds the server by itself, shows your movies, and plays them.
- **`desktop/`**: a Mac app (Rust, [GPUI](https://www.gpui.rs)) that runs the server for you and manages your movie files.

## How it works

- **Discovery:** the server announces itself over Bonjour, so the TV app finds it without you typing an address.
- **Streaming:** files are sent over plain HTTP with byte-range support, so you can skip around a movie.
- **Formats Apple TV can't play** (MKV, AVI, DTS audio, 10-bit H.264, separate `.srt` subtitles):
  - The first time you open one, the server repackages it into an MP4 with ffmpeg and keeps that copy.
  - Video and audio are copied as is wherever possible, so this takes seconds and loses no quality.
  - Only formats Apple TV can't play are converted:
    - DTS and TrueHD audio become Dolby Digital Plus, keeping surround sound.
    - Old video formats like Xvid become H.264, using the Mac's hardware encoder.
  - Text subtitles, both embedded and `.srt`/`.ass` files next to the movie, become subtitle tracks you can pick in the player.
- **Thumbnails:** taken from a frame of the video. If there's a `Movie.jpg`, `Movie-poster.jpg`, or `poster.jpg` in a folder with one movie, that's used instead.
- **Resume:** the Apple TV remembers where you stopped. Movies show up in "Continue Watching", with "Resume" and "Start Over" buttons.
- **Browsers:** the server also has a simple web page, so phones and laptops can watch too.

## Run the server

Needs ffmpeg (`brew install ffmpeg`). Download the server for your computer from the [latest release](https://github.com/darasus/moviestream/releases/latest) (`moviestream-darwin-arm64.tar.gz` for an Apple Silicon Mac) and unpack it, or build it yourself with Go:

```bash
cd server && go build -o moviestream .
```

```bash
./moviestream ~/Movies
```

Options:

- `-port 8765`
- `-name "Living Room Mac"`: the name shown on the TV.
- `-prepare-all`: repackage every file that needs it in the background now, instead of the first time each one is opened. This uses extra disk space.
- `-cache <folder>`: where converted copies and thumbnails go. The default is `~/Library/Caches/moviestream`.

The first time it runs, macOS asks whether `moviestream` may accept incoming connections. Click **Allow**. The Mac has to be awake for the TV to stream.

## The Mac app

Instead of running the server in a terminal, you can use **Movies Server**, a Mac app with the server built in.

- **Sharing:** pick your movies folder once, and it starts sharing whenever the app is open. The toolbar shows the address other devices can use. "Stop Sharing" takes the library off the network.
- **Library:** every movie with its thumbnail, format, length and size, and whether Apple TV plays it as is, needs converting, or is converting right now (with progress). Search filters the list.
- **Per movie:**
  - **Convert Now:** start converting ahead of time, instead of when someone first opens it.
  - **Rename:** renames the file along with its subtitle and poster files.
  - **Show in Finder.**
  - **Move to Trash:** takes its subtitle and poster files too, so nothing is left behind, and you can put them back.
- **Server log:** at the bottom of the window.

Quitting the app stops the server. So does the app crashing or being force-quit: the server watches for that and shuts down too.

Download `Movies-Server-macOS.zip` from the [latest release](https://github.com/darasus/moviestream/releases/latest), unzip it and drag the app to Applications. It runs on Apple Silicon Macs and needs ffmpeg (`brew install ffmpeg`).

Or build it yourself (needs Rust, Go, Xcode and ffmpeg):

```bash
cd desktop && ./bundle.sh
```

That makes `desktop/dist/Movies Server.app`; drag it to Applications. While working on it, `cargo run -- ~/Movies` runs it against a folder without remembering that folder. Each pipeline run also attaches a zipped build of the app.

The app isn't signed with a developer certificate. When you download it or copy it to another Mac, macOS blocks it the first time; allow it under System Settings → Privacy & Security → Open Anyway.

## Put the app on your Apple TV

1. Pair the Apple TV with the Mac:
   - On the Apple TV: Settings → Remotes and Devices → Remote App and Devices.
   - On the Mac, in Xcode: Window → Devices and Simulators.
2. Open `tvos/Movies.xcodeproj` in Xcode.
3. In the **Movies** target → Signing & Capabilities, choose your Team (your Apple ID). If Xcode complains about the bundle ID, change it to something unique.
4. Choose your Apple TV as the run destination and press Run.

With a free Apple ID, the app stops opening after 7 days and has to be run from Xcode again. A paid Apple Developer account ($99/year) makes it last a year, and TestFlight is another option.

If you add Swift files, run `xcodegen generate` in `tvos/` to update the project (`brew install xcodegen`).
The app icon and Top Shelf images are drawn by `tvos/scripts/make_icons.swift` (`swift scripts/make_icons.swift Movies`).

## Build pipeline

`.github/workflows/build.yml` runs on every push to `master`, including merged pull requests. You can also start it from the Actions tab.

- **Server:** checks formatting, runs `go vet` and the tests, and builds binaries for macOS and Linux (arm64 and x86-64). They're attached to the run as the `moviestream-server` artifact.
- **Apple TV app:** builds the app for the tvOS Simulator, without code signing.
- **Desktop app:** checks formatting, runs clippy and the tests, and builds `Movies Server.app`. The app is attached to the run as the `movies-server-app` artifact.

### Releases

Pushing a tag that starts with `v` runs the same checks and, if they all pass, publishes a [GitHub Release](https://github.com/darasus/moviestream/releases):

```bash
git tag v0.2.0 && git push origin v0.2.0
```

The release has the Mac app (stamped with the tag's version), the server for each platform, a `SHA256SUMS.txt`, and notes listing the changes since the last release. Unlike run artifacts, release downloads don't need a GitHub login and don't expire. The Apple TV app isn't included, because it's installed from Xcode.

## Limits, on purpose

- No accounts or passwords. Anyone on your Wi-Fi can watch.
- No movie info service (plots, cast). Titles and years come from file names like `The.Matrix.1999.1080p.mkv`.
- Picture-based subtitles from Blu-ray/DVD rips (PGS/VobSub) are skipped, because they would need OCR.
- Converted copies stay in the cache folder until you delete it.
