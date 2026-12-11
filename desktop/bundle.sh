#!/bin/sh
# Builds "Movies Server.app": the desktop app with the moviestream server inside it.
# Usage: ./bundle.sh [output folder]   (default: dist/)
set -eu
cd "$(dirname "$0")"
out="${1:-dist}"
app="$out/Movies Server.app"
# The app's version: $VERSION if set (the pipeline sets it from the release tag), else Cargo.toml's.
version="${VERSION:-$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)}"

cargo build --release
(cd ../server && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o "../desktop/target/release/moviestream" .)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp target/release/movies-server "$app/Contents/MacOS/"
cp target/release/moviestream "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Movies Server</string>
  <key>CFBundleDisplayName</key><string>Movies Server</string>
  <key>CFBundleIdentifier</key><string>dev.moviestream.desktop</string>
  <key>CFBundleExecutable</key><string>movies-server</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Movies Server shares your movies with Apple TVs on your network.</string>
</dict>
</plist>
PLIST
# Ad-hoc signature so macOS runs it on this Mac.
codesign --force --deep --sign - "$app"
echo "Built $app"
