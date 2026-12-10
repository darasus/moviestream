# Movies: a minimal Plex alternative for your home network

[![Build](https://github.com/darasus/moviestream/actions/workflows/build.yml/badge.svg)](https://github.com/darasus/moviestream/actions/workflows/build.yml)

Two parts:

- **`server/`**: a small Go program that runs on your Mac and serves a folder of movies.
- **`tvos/`**: an Apple TV app (SwiftUI) that finds the server by itself, shows your movies, and plays them.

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

Needs Go and ffmpeg (`brew install go ffmpeg`).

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

## Limits, on purpose

- No accounts or passwords. Anyone on your Wi-Fi can watch.
- No movie info service (plots, cast). Titles and years come from file names like `The.Matrix.1999.1080p.mkv`.
- Picture-based subtitles from Blu-ray/DVD rips (PGS/VobSub) are skipped, because they would need OCR.
- Converted copies stay in the cache folder until you delete it.
