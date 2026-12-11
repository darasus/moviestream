# MovieStream: a minimal Plex alternative for your home network

[![Build](https://github.com/darasus/moviestream/actions/workflows/build.yml/badge.svg)](https://github.com/darasus/moviestream/actions/workflows/build.yml)

Three parts:

- **`server/`**: a small Go program that runs on your Mac and serves a folder of movies.
- **`tvos/`**: an Apple TV app (SwiftUI) that finds the server by itself, shows your movies, and plays them.
- **`desktop/`**: MovieStream for Mac (Rust, [GPUI](https://www.gpui.rs)), an app that runs the server for you and manages your movie files.

## Install

- **Mac:** download [MovieStream.dmg](https://github.com/darasus/moviestream/releases/latest/download/MovieStream.dmg) from the latest release, open it and drag MovieStream to Applications. It needs an Apple Silicon Mac and ffmpeg (`brew install ffmpeg`). After that it updates itself.
- **Apple TV:** MovieStream is in TestFlight. Install the TestFlight app on the Apple TV, sign in with the Apple Account that was added as a tester, and install MovieStream from there. New versions show up in TestFlight with each release.

## How it works

- **Discovery:** the server announces itself over Bonjour, so the TV app finds it without you typing an address.
- **Streaming:** files are sent over plain HTTP with byte-range support, so you can skip around a movie.
- **Formats Apple TV can't play** (MKV, AVI, DTS audio, 10-bit H.264, separate `.srt` subtitles):
  - When one appears in the folder, the server repackages it into an MP4 with ffmpeg and keeps that copy. It waits until the file has stopped changing for a minute, so a movie still copying or downloading isn't converted half-done.
  - The original file stays as it is; the copy goes in the cache folder.
  - Video and audio are copied as is wherever possible, so this takes seconds and loses no quality.
  - Only formats Apple TV can't play are converted:
    - DTS and TrueHD audio become Dolby Digital Plus, keeping surround sound.
    - Old video formats like Xvid become H.264, using the Mac's hardware encoder.
  - Text subtitles, both embedded and `.srt`/`.ass` files next to the movie, become subtitle tracks you can pick in the player.
- **Covers and details:** the server looks each movie up on [TMDB](https://www.themoviedb.org) by the title and year in its file name, and keeps its poster, backdrop, real title, description, genres, rating and trailer. Each movie is looked up once; ones TMDB doesn't know keep the file name's title and a frame from the video. A `Movie.jpg`, `Movie-poster.jpg`, or `poster.jpg` in a folder with one movie is used as its poster instead.
- **Watch progress:** the server keeps where you stopped in each movie, so every Apple TV, the browser page and the Mac app show the same thing: a progress bar on the poster, "Continue Watching", "Resume" and "Start Over", and a checkmark once a movie is watched (past 95%, or with "Mark as Watched").
- **Trailers:** a Trailer button wherever TMDB lists one. Trailers are on YouTube: the Mac app and browsers play them in a window, and the Apple TV opens them in the YouTube app (tvOS apps can't show web pages, and YouTube videos only play in YouTube's own player).
- On **Home**, play a featured movie, pick up where you left off in Continue Watching, or browse all your movies. On Apple TV, search by title or genre and select the server name to refresh or change servers.
- In a **browser**, open the server address on a phone or laptop. Select a movie for details, playback and watch controls. Press `/` to search by title, genre or file name. Library lets you filter by watch status.

## Run the server

The Mac app runs the server for you. To run it on its own, for example on a Linux machine, build it with Go. It needs ffmpeg (`brew install ffmpeg`).

```bash
cd server && go build -o moviestream .
```

```bash
./moviestream ~/Movies
```

Options:

- `-port 8765`
- `-name "Living Room Mac"`: the name shown on the TV.
- `-prepare-all=false`: convert a file only the first time it's opened. By default every file the TV can't play as is gets converted in the background, once it has stopped changing for a minute (so a movie still being copied or downloaded waits). The original is never touched: the converted copy goes in the cache folder and takes about as much space again.
- `-cache <folder>`: where converted copies, thumbnails and TMDB pictures go. The default is `~/Library/Caches/moviestream`.
- `-data <folder>`: where watch progress is kept. The default is `~/Library/Application Support/moviestream`.
- The `TMDB_TOKEN` environment variable replaces the built-in TMDB key, for builds made without one.

The first time it runs, macOS asks whether `moviestream` may accept incoming connections. Click **Allow**. The Mac has to be awake for the TV to stream.

## The Mac app

Instead of running the server in a terminal, you can use **MovieStream**, a Mac app with the server built in.

- **Sharing:** pick your movies folder once, and it starts sharing whenever the app is open.
- In **Library**, filter movies by watch status. Press ⌘F to search by title, file name or genre. Progress bars show how far you got, and a checkmark means you finished the movie.
- Click a poster to see movie details and controls.
  - **Play, or Resume and Start Over:** plays in its own window with Apple's player (the one QuickTime uses: full screen, picture in picture, AirPlay, audio and subtitle choices). Where you stop is saved, so the Apple TV picks up from there, and the other way round.
  - **Trailer.**
  - **Mark as Watched / Unwatched,** for every Apple TV at once.
  - **Rename:** renames the file along with its subtitle and poster files.
  - **Show in Finder.**
  - **Move to Trash:** takes its subtitle and poster files too, so nothing is left behind, and you can put them back.
- **Settings** (the button at the top right, or ⌘,):
  - **Sharing:** the address other devices can use, Open in Browser, and Stop Sharing to take the library off the network.
  - **Movies Folder:** Choose Folder… to share another one.
  - **Updates:** the version you have, Check for Updates, and whether to check automatically.
  - **Server Log.**
- **Updates:** the app checks [Releases](https://github.com/darasus/moviestream/releases) when it starts and every six hours, downloads a new version in the background, and installs it when you quit, or right away with the **Restart to Update** button that appears at the top. Turn the scheduled checks off in Settings or with MovieStream → Check for Updates Automatically; Check for Updates… always works.

Quitting the app stops the server. So does the app crashing or being force-quit: the server watches for that and shuts down too.

To build it yourself (needs Rust, Go, Xcode and ffmpeg):

```bash
cd desktop && ./bundle.sh
```

That makes `desktop/dist/MovieStream.app` and `desktop/dist/MovieStream.dmg`. While working on it, `cargo run -- ~/Movies` runs it against a folder without remembering that folder. Each pipeline run also attaches a build of the DMG.

Releases from 0.2.0 on are signed with a Developer ID and notarized by Apple, so they open like any other app and update themselves. 0.1.0 (then called Movies Server) can't update itself: download the latest version once. Builds you make yourself, and pipeline builds of `master`, are signed ad hoc: macOS blocks them on another Mac until you allow them under System Settings → Privacy & Security → Open Anyway, and they don't update themselves.

An update is installed only if it matches the SHA-256 digest GitHub reports for the DMG, the DMG and the app in it are signed by the same Apple developer team as the app you have, and the app is the version the release names.

## Run the Apple TV app from Xcode

Releases go to TestFlight (see [Install](#install)). To run your own changes on the TV:

1. Pair the Apple TV with the Mac:
   - On the Apple TV: Settings → Remotes and Devices → Remote App and Devices.
   - On the Mac, in Xcode: Window → Devices and Simulators.
2. Open `tvos/Movies.xcodeproj` in Xcode.
3. In the **Movies** target → Signing & Capabilities, choose your Team (your Apple ID). If Xcode complains about the bundle ID, change it to something unique.
4. Choose your Apple TV as the run destination and press Run.

With a free Apple ID, the app stops opening after 7 days and has to be run from Xcode again. The Xcode project and target are still called Movies; the app shows up as MovieStream.

If you add Swift files, run `xcodegen generate` in `tvos/` to update the project (`brew install xcodegen`).
## MovieStream artwork

The apps share the ribbon logo in `server/web/mark.svg` and the icon background in `scripts/icon-background.svg`. After editing either SVG, run these commands from the repository root on macOS to regenerate the Mac and browser touch icons, Apple TV layers and Top Shelf images.

```sh
swift desktop/icon/make-icon.swift
swift tvos/scripts/make_icons.swift tvos/Movies
```

## Build pipeline

`.github/workflows/build.yml` runs on every push to `master`, including merged pull requests. You can also start it from the Actions tab.

- **Server:** checks formatting, runs `go vet` and the tests, and builds binaries for macOS and Linux (arm64 and x86-64). They're attached to the run as the `moviestream-server` artifact.
- **Apple TV app:** builds the app for the tvOS Simulator, without code signing.
- **Desktop app:** checks formatting, runs clippy and the tests, and builds `MovieStream.dmg`. It's attached to the run as the `moviestream-macos` artifact.

### Releases

First bump `version` in `desktop/Cargo.toml` and merge that to `master`. The app compares this version with the release tags to find updates, so the pipeline refuses a tag that doesn't match it. Then push the tag:

```bash
git tag v0.2.0 && git push origin v0.2.0
```

That runs the same checks and, if they all pass:

- publishes a [GitHub Release](https://github.com/darasus/moviestream/releases) with one file, `MovieStream.dmg`, signed with your Developer ID and notarized, plus notes listing the changes since the last release;
- uploads the Apple TV app to TestFlight with the same version, and says in the release notes which build it is.

Release downloads don't need a GitHub login and don't expire.

**Mac signing.** Run this with your "Developer ID Application" certificate exported from Keychain Access (My Certificates → right-click → Export, with a password). It asks for the export password, your Apple ID and an [app-specific password](https://account.apple.com), checks them with Apple, and stores the `MAC_CSC_LINK`, `MAC_CSC_KEY_PASSWORD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD` and `APPLE_TEAM_ID` secrets. Without them a release is signed ad hoc and can't update itself.

```bash
./scripts/setup-signing.sh ~/Downloads/Certificates.p12
```

**TestFlight**, once:

1. Register the bundle ID `dev.moviestream.tv` at [developer.apple.com](https://developer.apple.com/account/resources/identifiers/list) → Identifiers → +.
2. In [App Store Connect](https://appstoreconnect.apple.com/apps), add a new tvOS app with that bundle ID. The store name has to be unique across the App Store; the TV shows the name from the app itself, MovieStream.
3. Under the app's TestFlight tab, add yourself (and anyone else) to an internal testing group with automatic distribution.
4. In Users and Access → Integrations → Team Keys, create a key with the Admin role, download the `.p8` file, and run this. It checks the key with Apple and stores the `ASC_KEY_P8`, `ASC_KEY_ID` and `ASC_ISSUER_ID` secrets:

```bash
./scripts/setup-testflight.sh ~/Downloads/AuthKey_XXXXXXXXXX.p8
```

Without these secrets the release still publishes the DMG, and its notes say the TV app wasn't uploaded.

**TMDB**, once: [create a free API key](https://www.themoviedb.org/settings/api) and store its API Read Access Token as the `TMDB_TOKEN` secret. This asks for it without showing it:

```bash
gh secret set TMDB_TOKEN -R darasus/moviestream
```

Every release builds it into the server, so all copies of MovieStream show covers and descriptions without anyone entering a key. Like any key inside an app, someone determined can dig it out; TMDB keys only read public movie data, and you can replace it on TMDB's site if it's ever abused. Without the secret a release works but shows file names and video frames. Local builds take it the same way: `TMDB_TOKEN=… ./bundle.sh`.

To sign a local build like a release, pass the identity from your keychain: `SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./bundle.sh`.

## Limits, on purpose

- No accounts or passwords. Anyone on your Wi-Fi can watch.
- Without TMDB, titles and years come from file names like `The.Matrix.1999.1080p.mkv`.
- Picture-based subtitles from Blu-ray/DVD rips (PGS/VobSub) are skipped, because they would need OCR.
- Converted copies stay in the cache folder until you delete it.
