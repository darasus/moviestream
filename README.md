![MovieStream](docs/moviestream.webp)

<p align="center">
  <strong>Stream movies from your Mac to Apple TV or a browser on your home network.</strong>
</p>

<p align="center">
  <a href="https://github.com/darasus/moviestream/releases/latest/download/MovieStream.dmg"><strong>Download for Mac</strong></a>
  &nbsp; · &nbsp; <a href="#run-the-server">Server</a>
  &nbsp; · &nbsp; <a href="docs/development.md">Build guide</a>
</p>

Choose a movie folder on your Mac. MovieStream finds posters, prepares files for playback and remembers where you stopped. Pause on the TV and pick up on your laptop.

<details>
<summary><strong>Explore the library</strong></summary>

On Mac, Apple TV and the web, choose a movie to see its details and pick up where you left off. Here’s the browser view with a sample title.

![Movie details for Beyond the Horizon with 1 hour 14 minutes left and controls to resume, start over or mark as watched](docs/browser.jpg)

On Mac, press <kbd>⌘</kbd> + <kbd>F</kbd> to search. In a browser, press <kbd>/</kbd>. Both search by title, genre or file name and let you filter the library by watch status. Apple TV search supports titles and genres.

</details>

## Install

1. **Prepare your Mac.** On an Apple Silicon Mac, install FFmpeg with `brew install ffmpeg`.
2. **Share a folder.** Open [MovieStream.dmg](https://github.com/darasus/moviestream/releases/latest/download/MovieStream.dmg), drag MovieStream to Applications, then launch it and choose your movies folder. Allow incoming connections if macOS asks.
3. **Choose a screen.** Keep your Mac awake while you watch. You can close the MovieStream window and keep streaming.

| Where to watch | How to connect |
| --- | --- |
| **Apple TV** | Open TestFlight with the Apple Account invited to test MovieStream. Install and launch the app, then select your Mac. Bonjour finds it automatically. |
| **Phone, tablet or laptop** | Open the address shown in **Settings → Sharing** on your Mac. Use **Open in Browser** to watch on the Mac itself. |

> [!NOTE]
> Anyone on your network can watch without a password. MovieStream uses plain HTTP, so share only on a trusted network. **Stop Sharing** or quit the Mac app to take your library offline.

## Your library

- **Continue Watching** shows how much time is left. The server syncs progress across devices and marks a movie watched at 95%. You can also mark it watched or unwatched yourself.
- **Posters and details** come from [TMDB](https://www.themoviedb.org). Use a title and year like `The.Matrix.1999.1080p.mkv` for better matches. If a movie isn't recognized, MovieStream uses its file name and a frame from the video.
- **Subtitles and surround sound** work through the player's track menus. MovieStream prepares incompatible files in the background and keeps the originals intact.

<details>
<summary><strong>Custom posters, subtitles and conversion</strong></summary>

Put `Movie.jpg` or `Movie-poster.jpg` beside `Movie.mkv` to override the downloaded poster. A folder with just one movie can also use `poster.jpg`. Embedded text subtitles and adjacent `.srt` or `.ass` files become selectable tracks. Picture-based subtitles such as PGS and VobSub are skipped.

After a file stops changing for a minute, FFmpeg prepares an MP4 if needed. It copies compatible video and audio tracks directly, including those inside MKV or AVI files. It converts DTS and TrueHD audio to Dolby Digital Plus and incompatible video such as Xvid or 10-bit H.264 to H.264, using hardware encoding on Mac.

The cached copy can take about as much space as the original and stays until you delete it. Playback supports HTTP byte ranges so you can seek without downloading the whole movie.

</details>

<details>
<summary><strong>Mac controls and updates</strong></summary>

Click a poster to see details, reveal the file in Finder, rename it or move it to the Trash. Renaming and trashing also include matching subtitle and poster files.

The red close button and <kbd>⌘</kbd> + <kbd>W</kbd> hide the library window. MovieStream keeps running in the background. Click its menu bar icon to show the window, open Settings, watch in a browser, start or stop sharing, or quit. **Quit MovieStream** (<kbd>⌘</kbd> + <kbd>Q</kbd>) stops the server.

Open **Settings** with <kbd>⌘</kbd> + <kbd>,</kbd> to change the movies folder, manage sharing, see the server log or check for updates. The server also stops if the app crashes.

Release builds check for updates at launch and every six hours. Downloaded updates install when you quit or choose **Restart to Update**. Turn off scheduled checks in Settings and use **Check for Updates** whenever you like.

Builds from source also include playback in the Mac app with full screen, Picture in Picture, AirPlay and track selection. When TMDB lists a trailer, it opens in a window on Mac or in the browser, and in the YouTube app on Apple TV.

</details>

## Run the server

The Mac app includes the server. To run it separately on macOS or Linux, install Go 1.22 or later and FFmpeg, then run these commands from the repository root.

```sh
cd server
go build -o moviestream .
./moviestream ~/Movies
```

Open [localhost:8765](http://localhost:8765) on that computer or use the network address printed in the terminal on another device.

<details>
<summary><strong>Server options and storage</strong></summary>

| Option | What it controls |
| --- | --- |
| `-port 8765` | HTTP port for the library and streams |
| `-name "Living Room Mac"` | Server name shown on Apple TV |
| `-prepare-all=false` | Prepare incompatible files on first use instead of in the background |
| `-cache <folder>` | Converted copies, thumbnails and TMDB pictures. Defaults to `~/Library/Caches/moviestream` on macOS. |
| `-data <folder>` | Watch history. Defaults to `~/Library/Application Support/moviestream` on macOS. |

Set the `TMDB_TOKEN` environment variable to supply or override the built-in TMDB key. Without a key, MovieStream uses file names and video frames.

</details>

## Development

[![Build](https://github.com/darasus/moviestream/actions/workflows/build.yml/badge.svg?branch=master)](https://github.com/darasus/moviestream/actions/workflows/build.yml)

[Mac app](desktop/) · [Apple TV app](tvos/) · [Go server](server/) · [Developer guide](docs/development.md) · [Releases](https://github.com/darasus/moviestream/releases)
