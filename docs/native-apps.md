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

Choose **Choose Folder** on Mac, **Share a Movies Folder** on Windows or run the [standalone server](../README.md#run-the-server). The desktop builds bundle the Go server. Install FFmpeg and ffprobe on the hosting computer and make them available on PATH. Only one host can bind port 8765 on the same machine. Sharing allows unauthenticated HTTP access to the selected library on your network. Only share on a trusted LAN.

Choose the advertised server on Apple or Android devices, or enter its address, for example `192.168.1.20:8765`. On Windows use the address field. Hosting on Windows works without Bonjour, but other devices need the address unless `dns-sd` is installed on the host. Allow incoming connections on your private network. The Android emulator can reach the development machine at `10.0.2.2:8765`.

Browse titles, search, select an episode, request preparation, resume playback or change watched status. The server stores watch history. The clients use native track menus, so playback support depends on installed codecs, especially HEVC and multichannel audio. The server currently prepares files using the same compatibility rules as Apple TV.

The Swift Mac app keeps sharing when the window closes. Use the menu bar to reopen it, stop sharing or quit. Closing the Windows window stops its server. The Mac app manages files, metadata, converted copies and updates. Only locally hosted libraries expose file and storage controls. The Windows preview covers folder hosting and playback.

## Apple builds

Open the project for the target in Xcode. Use iOS 17+, tvOS 17+ or macOS 13+. Select a signing team when building for a physical Apple device. The Mac build script uses Go 1.22+ and signs the embedded executable. The Swift Mac bundle uses the same identifier and settings file as the previous desktop app. Quit the old host before starting the new one.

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
./gradlew testDebugUnitTest lintDebug assembleDebug bundleDebug
adb -s DEVICE_SERIAL install -r app/build/outputs/apk/debug/app-debug.apk
```

One APK exposes both the standard launcher and Android TV Leanback launcher. On a TV, use the D-pad and Select to connect, open a series, choose an episode and play. Back returns to the library. To test progress across devices, play for at least 15 seconds, exit playback, and refresh the library on the second device. The debug APK and AAB are for development only.

## Windows

Use Windows x64, the .NET 10 SDK, Go 1.22+ and the Windows SDK. The project restores WinUI dependencies from NuGet and compiles the Go executable into the publish directory. Run from PowerShell in the repository root.

```powershell
dotnet publish windows/MovieStream.csproj -c Release -r win-x64 -o build/windows
& .\build\windows\MovieStream.exe
```

Keep the publish directory together. The main executable needs its DLLs, resources and `moviestream-server.exe`. The [native workflow](../.github/workflows/native.yml) builds these previews without changing signing or publishing for the current Mac and TV releases.
