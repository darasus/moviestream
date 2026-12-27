# Native MovieStream apps

The Mac DMG builds the Swift desktop client. The iPhone, iPad, Android, Android TV and Windows clients are development previews. They all speak the same Go server API on the local network.

| Devices | Project | UI and player |
| --- | --- | --- |
| iPhone and iPad | `apple/MovieStream.xcodeproj`, iOS scheme | SwiftUI and AVPlayerViewController |
| Mac | `apple/MovieStream.xcodeproj`, Mac scheme | SwiftUI, AppKit and AVPlayerView |
| Apple TV | `tvos/Movies.xcodeproj`, Movies scheme | SwiftUI and AVPlayerViewController |
| Android phones, tablets and Android TV | `android/`, app module | Kotlin, Jetpack Compose and Media3 ExoPlayer |
| Windows x64 | `windows/MovieStream.csproj` | C#, WinUI 3 and MediaPlayerElement |

## Try a library

Choose **Choose Folder** on Mac, **Choose folder** on Windows or run the [standalone server](../README.md#run-the-server). The desktop builds include the Go server, FFmpeg and ffprobe. Only the standalone server needs FFmpeg and ffprobe on PATH. Only one host can bind port 8765 on the same machine. Sharing allows unauthenticated HTTP access to the selected library on your network. Only share on a trusted LAN.

Choose a discovered server on your device or enter its address, for example `192.168.1.20:8765`. The Windows desktop app advertises its library and discovers other hosts over multicast DNS without installing Bonjour. If multicast is blocked, use the address in Settings. Allow incoming connections on your private network. The Android emulator can reach the development machine at `10.0.2.2:8765`.

Browse titles, search, select an episode, request preparation, resume playback or change watched status. The server stores watch history. The clients use native track menus, so playback support depends on installed codecs, especially HEVC and multichannel audio. The server currently prepares files using the same compatibility rules as Apple TV.

Both desktop apps keep a shared folder online after you close the library window. Reopen the app or quit from the Mac menu bar or Windows system tray. File, storage and match controls are available only for folders hosted on this computer.

## Apple builds

Open the project for the target in Xcode. Use iOS 17+, tvOS 17+ or macOS 13+. Select a signing team when building for a physical Apple device. The Mac build script [downloads and verifies the server](development.md#desktop-server-dependency) with Python 3 and curl, builds the media tools and signs all three executables. Install pkg-config and NASM with `brew install pkgconf nasm` before building the Mac scheme. The Swift Mac bundle uses the same identifier and settings file as the previous desktop app. Quit the old host before starting the new one.

```sh
xcodebuild -project apple/MovieStream.xcodeproj -scheme iOS \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project apple/MovieStream.xcodeproj -scheme Mac \
  -configuration Release -destination 'platform=macOS' -derivedDataPath build/apple build
open build/apple/Build/Products/Release/MovieStream.app
```

The Xcode projects are checked in. After changing source membership, regenerate with `(cd apple && xcodegen generate)` or `(cd tvos && xcodegen generate)`. The new projects reference the original model, stores, playback session and stream loader under `tvos/Movies` directly. The iOS and Apple TV apps also share the player controller. The layouts live in `apple/iOS` and `apple/Mac`. Connection handling lives in `apple/Shared`.

Run the playback UI check on a test simulator. It generates a silent test clip with FFmpeg, starts a loopback-only server on port 18765 with temporary data, seeds a position, resumes in the app and checks that progress advanced. Use a disposable simulator because the app remembers the test connection.

```sh
xcrun simctl list devices available
SIMULATOR_UDID="your-simulator-id" scripts/test-ios.sh
```

See the [Apple TV instructions and buffering tests](development.md#run-the-apple-tv-app-from-xcode) for the existing TV target.

## Android and Android TV

Open `android/` in Android Studio or use the Gradle wrapper with JDK 21, Android SDK 36 and Build Tools 36.0.0. Set `ANDROID_HOME` or configure the SDK location in the ignored `android/local.properties`.

```sh
cd android
./gradlew testDirectDebugUnitTest testPlayDebugUnitTest lintDirectDebug lintPlayDebug assembleDebug bundlePlayDebug
adb -s DEVICE_SERIAL install -r app/build/outputs/apk/play/debug/app-play-debug.apk
```

Both the Google Play bundle and the direct APK expose both the standard launcher and Android TV Leanback launcher. On a TV, use the D-pad and Select to connect, open a series, choose an episode and play. Back returns to the library. To test progress across devices, play for at least 15 seconds, exit playback, and refresh the library on the second device. The debug APK and AAB are for development only.

## Windows

Use Windows x64, the .NET 10 SDK, Python 3 on PATH as `python`, curl and the Windows SDK. The project restores WinUI dependencies from NuGet and [installs the verified server](development.md#desktop-server-dependency) in the publish directory. Build the media tools from the repository root on Ubuntu 24.04 (WSL works). CI uses the same cross-compile step. Run it again when the build script changes.

```sh
sudo apt-get update
sudo apt-get install -y build-essential curl xz-utils gcc-mingw-w64-x86-64-win32 nasm pkg-config
bash scripts/build-media.sh windows-x64
```

With `build/media/windows-x64/` in place, run from PowerShell in the repository root.

```powershell
dotnet publish windows/MovieStream.csproj -c Release -r win-x64 -o build/windows
& .\build\windows\MovieStream.exe
```

Keep the publish directory together. The main executable needs its DLLs, resources, `moviestream-server.exe`, `ffmpeg.exe` and `ffprobe.exe`. For automatic updates use the installer from the [release workflow](../.github/workflows/build.yml).

### Using the Windows app

- Choose a folder to share on a trusted network. The system tray menu opens the app, stops sharing or quits. To resume sharing on launch, turn on **Settings → Resume sharing when MovieStream opens**. Stopping sharing turns that preference off.
- Use **Ctrl+F** to search, **Ctrl+O** to open a folder, **F5** to refresh, **Esc** to go back and **Ctrl+Q** to quit. Pick a season to browse a show. The In Progress filter includes rewatches.
- Open a title to play, queue a conversion, cancel autoplay or open a trailer in your browser. Use **J** and **L** to skip ten seconds, **K** to play or pause, **M** to mute and **F** for full screen. Select the track menu for audio and subtitles. The mini player uses Windows compact overlay. Use Cast for compatible Windows receivers. Codec and track availability depend on the machine.
- When hosting, use **Fix match** to search TMDB or restore the automatic result. Rename and Recycle show the affected video and matching companion files. Use Explorer for network and removable drives.
- Settings includes storage, on-demand preparation, server logs and update checks. Clearing unused copies switches this folder to on-demand preparation. Installed builds check on launch and every six hours when automatic checks are enabled. Downloaded versions install on quit or when you choose **Restart to update**.

Run `dotnet run --project tests/Windows -c Release` on any .NET 10 machine for catalog, path and companion tests. Append `-- --server /path/to/moviestream` to exercise a local server binary with FFmpeg on PATH, temporary storage and a generated clip. A clean Windows CI desktop also runs `scripts/test-windows-launch.ps1` to check window creation and shutdown.
