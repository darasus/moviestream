![MovieStream](docs/moviestream.webp)

<p align="center">
  <strong>Stream movies from Mac or Windows to your phone, tablet, TV or browser.</strong>
</p>

<p align="center">
  <a href="https://github.com/darasus/moviestream/releases/latest/download/MovieStream.dmg"><strong>Download for Mac</strong></a>
  &nbsp; · &nbsp; <a href="#run-the-server">Server</a>
  &nbsp; · &nbsp; <a href="docs/development.md">Build guide</a>
</p>

Choose a movie folder on your Mac or Windows PC. MovieStream finds posters, prepares files for playback and remembers where you stopped. Pause on the TV and pick up on your laptop.

This repository contains the [MIT-licensed](LICENSE) native apps for macOS, iOS, iPadOS, tvOS, Android and Windows. The desktop apps bundle a separately distributed media server. The server, its browser player and the [MovieStream website](https://getmoviestream.com) are maintained privately and are outside the apps’ MIT license.

<details>
<summary><strong>Explore the library</strong></summary>

On Mac, Windows, Apple TV and the web, choose a movie to see its details and pick up where you left off. Here’s the browser view with a sample title.

![Movie details for Beyond the Horizon with 1 hour 14 minutes left and controls to resume, start over or mark as watched](docs/browser.jpg)

Search with <kbd>⌘</kbd> + <kbd>F</kbd> on Mac or <kbd>Ctrl</kbd> + <kbd>F</kbd> on Windows. In a browser, press <kbd>/</kbd>. These apps search by title, genre or file name and let you filter the library by watch status. Apple TV search supports titles and genres.

</details>

## Install

Starting with 0.8.4, sharing a library on Mac or Windows starts a 14-day trial, including when you upgrade. After that, a [US$9.99 one-time license](https://getmoviestream.com/license.html) covers five devices at a time, including the host and any phones, computers or TVs watching. Open **Settings → Manage License** on the host while sharing. Activation and periodic license checks need internet access. Videos and viewing history stay on your server.

1. **Install MovieStream.** On an Apple Silicon Mac, open [MovieStream.dmg](https://github.com/darasus/moviestream/releases/latest/download/MovieStream.dmg) and drag MovieStream to Applications. On Windows x64, run the [Setup.exe installer](https://github.com/darasus/moviestream/releases/latest). Both apps include FFmpeg and ffprobe.
2. **Share a folder.** Launch MovieStream and choose your movies folder. Allow incoming connections on your private network if prompted.
3. **Choose a screen.** You can close the MovieStream window and keep streaming. Leave your computer running and connected to the network.

| Where to watch | How to connect |
| --- | --- |
| **iPhone, iPad and Apple TV** | Open TestFlight with the Apple Account invited to test MovieStream. Install and launch the app, then select your Mac. Bonjour finds it automatically. |
| **Android and Android TV** | Install [MovieStream.apk](https://github.com/darasus/moviestream/releases/latest/download/MovieStream.apk). Choose your server and approve future updates in the app. |
| **Windows x64** | Run the [Setup.exe installer](https://github.com/darasus/moviestream/releases/latest), then connect to a server or share a folder. Windows builds are unsigned previews until signing is enabled. Check the release notes for the signing status. The app checks for updates at launch. |
| **Browser** | Open the address shown in **Settings → Sharing** on your Mac. Use **Open in Browser** to watch on the Mac itself. |

> [!NOTE]
> Anyone on your network can watch without a password. MovieStream uses plain HTTP, so share only on a trusted network. **Stop Sharing** or quit the Mac app to take your library offline.

## Your library

- **TV shows** appear as one card when MovieStream finds two or more episodes with the same show name and year. Open the card to browse by season. Use names like `Harbor (2026) - S01E02 - Fog.mkv`, `Harbor.1x02.mkv` or `Harbor/Season 1/02 - Fog.mkv`. Keep the year consistent across episodes. Each file keeps its own watch history and playback controls.
- **Continue Watching** shows how much time is left. The server syncs progress across devices and marks a movie watched at 95%. You can also mark it watched or unwatched yourself.
- **Posters and details** come from [TMDB](https://www.themoviedb.org). Use a title and year like `The.Matrix.1999.1080p.mkv` for better matches. If a movie isn't recognized, MovieStream uses its file name and a frame from the video.
- **Subtitles and surround sound** work through the player's track menus. MovieStream prepares incompatible files in the background and keeps the originals intact.

### Playback and library controls

- **Play When Ready** on Mac, Windows, Apple TV or the web moves a movie to the front of the queue. The current conversion finishes first. Keep the details open to start playback automatically or choose **Cancel Autoplay** to prepare without playing. Some browsers require a final click on **Play**.
- **Preparation status** shows the queue position, then a percentage and an estimated time remaining once the conversion has made progress. **Try Again** retries a failed preparation. Opening a queued movie on Apple TV also prioritizes it.
- **Computer sleep** is delayed during playback and for about 90 seconds after the last stream or playback update. The display can sleep. Keep the laptop lid open and avoid putting the Mac to sleep manually.
- **Settings → Converted Copies** on Mac and Windows shows storage across all folders. Turn off **Prepare automatically** for the selected folder to prepare movies on demand. **Clear Unused Copies** also switches this folder to on-demand mode. It removes idle conversions across folders, preserving active streams, ongoing conversions, originals and history.
- **Fix Match…** in Mac and Windows movie details lets you search TMDB by title and choose the correct release. Select **Restore Automatic Match** to undo a correction. Search requires a TMDB key. A poster beside the movie still takes precedence.
- **Watch history** follows a rename within the same library. Replacing the video, changing its modification time or choosing a different library root can give it a new identity. On upgrade, open your usual movies folder first so old history can be matched by relative path and runtime.

<details>
<summary><strong>Custom posters, subtitles and conversion</strong></summary>

Put `Movie.jpg` or `Movie-poster.jpg` beside `Movie.mkv` to override the downloaded poster. A folder with just one movie can also use `poster.jpg`. Embedded text subtitles and adjacent `.srt` or `.ass` files become selectable tracks. Picture-based subtitles such as PGS and VobSub are skipped.

After a file stops changing for a minute, FFmpeg prepares an MP4 if needed. It copies compatible video and audio tracks directly, including those inside MKV or AVI files. It converts DTS and TrueHD audio to Dolby Digital Plus and incompatible video such as Xvid or 10-bit H.264 to H.264, using hardware encoding on Mac.

The cached copy can take about as much space as the original. Playback supports HTTP byte ranges so you can seek without downloading the whole movie.

</details>

<details>
<summary><strong>Mac controls and updates</strong></summary>

Click a poster to see details, reveal the file in Finder, rename it or move it to the Trash. Renaming and trashing also include matching subtitle and poster files.

The red close button and <kbd>⌘</kbd> + <kbd>W</kbd> hide the library window. MovieStream keeps running in the background. Click its menu bar icon to show the window, open Settings, watch in a browser, start or stop sharing, or quit. **Quit MovieStream** (<kbd>⌘</kbd> + <kbd>Q</kbd>) stops the server.

Open **Settings** with <kbd>⌘</kbd> + <kbd>,</kbd> to change the movies folder, manage sharing, see the server log or check for updates. The server also stops if the app crashes.

Release builds check for updates at launch and every six hours. Downloaded updates install when you quit or choose **Restart to Update**. Turn off scheduled checks in Settings and use **Check for Updates** whenever you like.

The Mac app supports playback with full screen, Picture in Picture, AirPlay and track selection. When TMDB lists a trailer, it opens in a window on Mac or in the browser, and in the YouTube app on Apple TV.

</details>

<details>
<summary><strong>Windows controls and updates</strong></summary>

Choose a nearby server or enter its address. To host a library, choose a folder on a trusted network. Closing the window while sharing keeps the server running in the system tray. Use the tray to reopen MovieStream, stop sharing or quit.

Open Settings to review storage, copy the server log or check for updates. Installed builds can check every six hours and install on quit. You can also restart to update immediately. See the [Windows guide](docs/native-apps.md#windows) for shortcuts and file controls.

</details>

## Run the server

The Mac and Windows apps include the server and its [media tools](docs/development.md#desktop-server-dependency). To run it separately on macOS or Linux, install FFmpeg and ffprobe. Download the `moviestream-*.tar.gz` archive for your OS and CPU from [server 0.8.4](https://github.com/darasus/moviestream/releases/tag/server-0.8.4), verify it against that release’s `SHA256SUMS`, then extract it and run `./moviestream ~/Movies`.

Open [localhost:8765](http://localhost:8765) on that computer or use the network address printed in the terminal on another device.

<details>
<summary><strong>Server options and storage</strong></summary>

| Option | What it controls |
| --- | --- |
| `-port 8765` | HTTP port for the library and streams |
| `-name "Living Room Mac"` | Server name shown on Apple TV |
| `-prepare-all=false` | Prepare incompatible files on first use instead of in the background |
| `-cache <folder>` | Converted copies, thumbnails and TMDB pictures. Defaults to `~/Library/Caches/moviestream` on macOS. |
| `-data <folder>` | Watch history, manual matches and preparation preferences. Defaults to `~/Library/Application Support/moviestream` on macOS. |

Set the `TMDB_TOKEN` environment variable to supply or override the built-in TMDB key. Without a key, MovieStream uses file names and video frames.

</details>

## Development

[![Build](https://github.com/darasus/moviestream/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/darasus/moviestream/actions/workflows/build.yml)

[Mac, iPhone and iPad](apple/) · [Apple TV](tvos/) · [Android](android/) · [Windows](windows/) · [Developer guide](docs/development.md) · [Releases](https://github.com/darasus/moviestream/releases)
