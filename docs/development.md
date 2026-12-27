# Building MovieStream

[Back to MovieStream](../README.md) · [Standalone server](../README.md#run-the-server) · [Release process](#releases)

Run commands from the repository root unless a step specifies another folder.

| Component | Built with | Purpose |
| --- | --- | --- |
| [apple](../apple/) | SwiftUI, AppKit and AVKit | Mac library host and player, iPhone and iPad clients |
| [android](../android/) | Kotlin, Compose and Media3 | Android phone, tablet and TV playback |
| [windows](../windows/) | C# and WinUI 3 | Windows x64 host and player |
| [desktop](../desktop/) | Swift, shell and Xcode configuration | Mac tests, version, signing and DMG packaging |
| [tvos](../tvos/) | SwiftUI and AVKit | Finds servers over Bonjour and plays movies on Apple TV |

See the [native build and testing guide](native-apps.md) for the preview targets.

## Desktop server dependency

The Mac and Windows apps run a separate media server executable. No private repository access is required. The first build uses Python 3 and curl to download a pinned [server 0.8.4 release](https://github.com/darasus/moviestream/releases/tag/server-0.8.4) archive. [The download script](../scripts/fetch-server.py) verifies its SHA-256 digest before extracting the executable.

[The media build script](../scripts/build-media.sh) verifies pinned sources and builds standalone `ffmpeg` and `ffprobe` executables with x264 for software encoding and VideoToolbox on Mac. It caches downloads in `build/downloads/` and compiled tools in `build/media/<target>/`. Delete that target directory to force a rebuild. The apps put these tools next to the server and set the search path only for the server process.

These FFmpeg builds include x264 and are distributed under GPL v2 or later. Each app includes [third-party notices](../scripts/media-tools.txt) and the license. The matching FFmpeg, x264 and zlib source archives and build script ship in `MovieStream-media-source.tar.gz` alongside the installers on the [release page](https://github.com/darasus/moviestream/releases).

For development with a different server, set `MOVIESTREAM_SERVER_BINARY` to an absolute path to a trusted executable for the target architecture. This overrides the download and checksum check. Use a single Mac architecture when testing a thin executable. The server and browser player are separate from the MIT-licensed app code.

## The Mac app

Install Xcode, Python 3 and pkg-config (`brew install pkgconf`). Intel and universal builds also need NASM (`brew install nasm`). Build the Mac app and disk image with the bundle script.

```sh
(cd desktop && ./bundle.sh)
```

The script creates `desktop/dist/MovieStream.app` and `desktop/dist/MovieStream.dmg`. Each build workflow also attaches a DMG.

Open the **Mac** scheme in `apple/MovieStream.xcodeproj` or run the bundled executable. The app uses the existing `dev.moviestream.desktop` identifier and reads `~/Library/Application Support/MovieStream/settings.json`. A folder passed as the first argument applies to the current session. Set `MOVIESTREAM_PROFILE` to an isolated directory to keep settings, history and cache separate and listen on loopback only. Only one host can bind the same port.

```sh
desktop/dist/MovieStream.app/Contents/MacOS/MovieStream ~/Movies
```

The previous Rust sources remain available under `desktop/src` for reference. The Mac build and release workflows use Swift exclusively for the desktop client. The Go server and FFmpeg continue to handle media preparation and streaming.

Run these checks before shipping. The integration suite uses a temporary folder, loopback and a generated silent video. It exercises the real Go server and AVKit player and requires a graphical Mac session.

```sh
desktop/test.sh
desktop/test.sh --integration
```

### Signing and updates

Official releases since 0.2.0 are signed with a Developer ID and notarized by Apple. Users of 0.1.0 (Movies Server) need to download the latest version once. Local builds and pull request builds use ad hoc signatures by default. They cannot update themselves, and macOS may require approval under **System Settings → Privacy & Security → Open Anyway** on another Mac.

Before installing an update, MovieStream checks the DMG against the SHA-256 digest on GitHub, verifies that the DMG and bundled app share the installed app's Apple developer team, and checks that the version matches the release.

## Run the Apple TV app from Xcode

[Install a release through TestFlight](../README.md#install) or run your changes directly on Apple TV.

1. Pair the Apple TV with your Mac. Open **Settings → Remotes and Devices → Remote App and Devices** on Apple TV and **Window → Devices and Simulators** in Xcode.
2. Open `tvos/Movies.xcodeproj`. In the **Movies** target, select your team under **Signing & Capabilities**. If Xcode rejects the bundle ID, choose a unique one.
3. Choose your Apple TV as the run destination and press **Run**.

With a free Apple ID, run the app from Xcode again after seven days. The project and target are called Movies. The app appears as MovieStream on the TV.

When you add Swift files, install XcodeGen with `brew install xcodegen` and run `(cd tvos && xcodegen generate)`.

### Test streaming recovery on macOS

Use the stream URL of a ready movie longer than a minute. This runs the TV player's loading and recovery code with a muted AVPlayer. It checks resume, a 17-second manual pause, recovery after two simulated playback failures and the retry limit. It does not update watch history.

```sh
swiftc tvos/Movies/{StreamLoader,PlaybackSession}.swift tvos/Tests/Playback.swift -o /tmp/test-playback
/tmp/test-playback http://127.0.0.1:8765/stream/MOVIE_ID
```

To test buffering, use the same executable with a local, high-bitrate MP4 longer than a minute. The loopback server limits the combined throughput of all requests to 8 MiB/s and interrupts delivery for 16 seconds. Playback must continue without pausing or replacing the player item.

```sh
go run tvos/Tests/buffering.go /tmp/test-playback /path/to/movie.mp4
```

On macOS 26 or newer, add `--scan` with a high-bitrate movie longer than four and a half minutes. A second reader scans 30 seconds starting at minute four on the same asset. This simulates a burst of distant track reads. The player must keep its place and continue through the outage using the data cached around the playhead.

```sh
go run tvos/Tests/buffering.go /tmp/test-playback /path/to/movie.mp4 --scan
```

### Test multitrack playback in the tvOS simulator

Use a booted Apple TV simulator and a high-bitrate movie with at least 90 seconds left at the chosen position. Pick a language tag available for both audio and subtitles. The test runs a muted `AVPlayerViewController`, switches both tracks and checks a full minute of continuous playback after the switch settles. The loopback server interrupts delivery for 16 seconds midway through the check. The script removes its temporary test app on exit.

```sh
xcrun simctl list devices booted
SIMULATOR_UDID="<tvOS simulator UDID>" TRACK_LANGUAGE=en START_SECONDS=20 \
  go run tvos/Tests/buffering.go tvos/Tests/simulator.sh /path/to/movie.mp4
```

## MovieStream artwork

All apps share the ribbon logo in `assets/mark.svg`. The Mac, iPhone and iPad targets use `apple/AppIcon.icon` for system backgrounds and appearance variants. Edit its layers in Icon Composer. Xcode generates the legacy icons during the build. Apple TV uses a separate layered icon. Its Top Shelf artwork and the Android assets use `scripts/icon-background.svg`.

After editing either SVG, run these commands from the repository root on macOS to refresh the Icon Composer foreground, Apple TV assets, shared in-app mark, Android icons and banner, and Windows icon.

```sh
swift scripts/make-icons.swift
swift tvos/scripts/make_icons.swift tvos/Movies
```

## Build pipeline

The [Build workflow](../.github/workflows/build.yml) tests pull requests to `main` without distribution credentials. It runs Swift desktop tests, Apple simulator builds, Android unit tests and lint, and Windows app tests. It also builds the Mac disk image and Windows installer.

## Releases

A push or merge to `main` automatically builds and releases the merged commit. Include `[skip release]` in the head commit message to run the build checks without publishing or uploading to TestFlight. No tag push is needed. The version is the greater of the floor in `desktop/Version.xcconfig` and the highest stable tag with its patch incremented. Raise the floor for a new minor or major series. Android uses major × 1,000,000 + minor × 1,000 + patch for in-place upgrades.

Release jobs sign the APK and AAB and sign and notarize the Mac disk image. Once all targets build, Xcode uploads both Apple clients. TestFlight processing must succeed before the [GitHub release](https://github.com/darasus/moviestream/releases) publishes the Mac DMG, Android packages, Windows installer, Velopack feed and SHA-256 checksums. Until `WINDOWS_SIGNING_PROFILE` is set, releases include an explicitly unsigned Windows preview. Once configured, Azure signing and verification must succeed before publishing. Pull request previews remain unsigned. A tester account is required for Apple mobile and TV builds.

Use **Re-run failed jobs** on the failed run to retry. For a fresh build of the latest commit, dispatch Build on `main`. A commit with a stable release tag is checked again without publishing another version. Runs on the same branch are serialized. While a release runs, GitHub may combine pending pushes into a single release of the latest commit.

### Android and Windows

Keep a secure offline backup of the original Android signing key. Supply a Base64-encoded PKCS#12 keystore with alias `moviestream` in `ANDROID_KEYSTORE_BASE64` and its password in `ANDROID_KEYSTORE_PASSWORD`. Replacing the key prevents existing installations from upgrading. The APK checks GitHub Releases and verifies the version, size and digest before handing installation to Android. Approve the system prompt on phones, tablets or TVs. Distribute this APK directly. Build the website APK with `assembleDirectRelease`. Use `bundlePlayRelease` for the Google Play AAB covering phones, tablets and Android TV. Only the direct flavor compiles the GitHub updater, its file provider and the package installation permission. Google Play manages updates for the Play flavor.

Use the Windows Setup.exe asset for installation. Velopack reads `releases.win.json` and downloads the matching full package from the latest GitHub release when the user chooses **Update and restart**.

### Windows signing

Only set `WINDOWS_SIGNING_PROFILE` after the certificate profile is active. The workflow never retries a failed signing operation as an unsigned build.

Use Azure CLI, GitHub CLI and jq. Sign in with `az login` and check `az account show` before provisioning. The [setup script](../scripts/setup-windows-signing.sh) uses the active subscription and the MovieStream repository.

1. Run `./scripts/setup-windows-signing.sh --create-basic` once. This creates a **billed** Basic Artifact Signing account in North Europe and assigns the signed-in user the identity verifier role on the account. The script stops if it finds an unrelated account.
2. In [Azure Portal](https://portal.azure.com/), open the account and select **Identity validations**. Submit a **Public Trust** organization request with the registered business details and complete Microsoft’s verification. See [Microsoft’s setup guide](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart).
3. While approval is pending, run `./scripts/setup-windows-signing.sh --connect` to configure the managed identity and GitHub variables without granting signing access.
4. After approval, run `./scripts/setup-windows-signing.sh --configure VALIDATION_ID` with the approved identity validation ID. This creates the public trust profile, grants a managed identity the signer role on that profile alone, and sets the five `WINDOWS_SIGNING_*` GitHub variables. No signing key is stored in the repository.
5. The managed identity trusts the immutable GitHub OIDC subject for this repository’s `main` branch. Velopack signs and timestamps binaries during packaging. The workflow checks the installer, embedded executables, publisher and feed digest before uploading the release assets. A signing failure blocks publication.

### Mac signing

Export your Developer ID Application certificate from **Keychain Access → My Certificates** as a password-protected `.p12` file. Run the setup script with its path.

```sh
./scripts/setup-signing.sh ~/Downloads/Certificates.p12
```

The script asks for the export password, Apple ID and an [app-specific password](https://account.apple.com). It checks them with Apple and stores `MAC_CSC_LINK`, `MAC_CSC_KEY_PASSWORD`, `APPLE_ID`, `APPLE_APP_SPECIFIC_PASSWORD` and `APPLE_TEAM_ID` as repository secrets. Missing signing credentials stop publication.

To sign a local build with your keychain identity, run `(cd desktop && SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./bundle.sh)`.

### TestFlight

To upload both Apple clients without changing the public GitHub release, specify a TestFlight version on the main branch.

```sh
gh workflow run build.yml --ref main -f testflight_version=0.8.0
```

For initial setup, follow these steps.

1. Register the bundle ID `dev.moviestream.tv` at [Apple Developer](https://developer.apple.com/account/resources/identifiers/list).
2. In [App Store Connect](https://appstoreconnect.apple.com/apps), create an app with that bundle ID and add both tvOS and iOS platforms. Set the app ID in `scripts/check-testflight.mjs`. The app appears as MovieStream on the TV.
3. Add testers to an internal TestFlight group with automatic distribution.
4. Under **Users and Access → Integrations → Team Keys**, create an Admin key and download its `.p8` file. Run the setup script with the file path.

```sh
./scripts/setup-testflight.sh ~/Downloads/AuthKey_XXXXXXXXXX.p8
```

The script checks the key with Apple and stores `ASC_KEY_P8`, `ASC_KEY_ID` and `ASC_ISSUER_ID`. Missing credentials stop publication.

### TMDB

The server handles metadata lookup. To override its key, set `TMDB_TOKEN` in the host process environment at runtime. Local builds need no metadata key. During publishing the desktop clients compile in the same distributable read-only TMDB key previously bundled in the server. As with all client-side configuration, this is recoverable. Keep Stripe and licensing secrets exclusively on the website backend.
