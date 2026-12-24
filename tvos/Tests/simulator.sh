#!/bin/bash
# Called by buffering.go with a loopback movie URL and --outage.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIMULATOR_UDID:?Set SIMULATOR_UDID to a booted tvOS simulator}"
: "${TRACK_LANGUAGE:?Set TRACK_LANGUAGE to the audio and subtitle language tag}"
tmp=$(mktemp -d)
app="$tmp/PlaybackCheck.app"
bundle=dev.moviestream.playback-check-$(uuidgen)
cleanup() {
  xcrun simctl uninstall "$SIMULATOR_UDID" "$bundle" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
mkdir "$app"
cp Movies/Info.plist "$app/Info.plist"
plutil -replace CFBundleIdentifier -string "$bundle" "$app/Info.plist"
plutil -replace CFBundleExecutable -string PlaybackCheck "$app/Info.plist"
plutil -replace CFBundleVersion -string 1 "$app/Info.plist"
plutil -replace CFBundleShortVersionString -string 1.0 "$app/Info.plist"
plutil -replace CFBundleName -string PlaybackCheck "$app/Info.plist"
plutil -replace CFBundleDevelopmentRegion -string en "$app/Info.plist"
plutil -replace UIDeviceFamily -json '[3]' "$app/Info.plist"
xcrun --sdk appletvsimulator swiftc -O -sdk "$(xcrun --sdk appletvsimulator --show-sdk-path)" \
  -target "$(uname -m)-apple-tvos17.0-simulator" Movies/{StreamLoader,PlaybackSession}.swift \
  Tests/SimulatorPlayback.swift -o "$app/PlaybackCheck"
codesign --force --sign - "$app"
xcrun simctl install "$SIMULATOR_UDID" "$app"
xcrun simctl launch --console "$SIMULATOR_UDID" "$bundle" "$1" "${START_SECONDS:-20}" "$TRACK_LANGUAGE" | tee "$tmp/run.log"
grep -q 'Passed tvOS multitrack playback' "$tmp/run.log"
