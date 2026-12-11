#!/bin/sh
# Builds "MovieStream.app" (the desktop app with the moviestream server inside it) and
# "MovieStream.dmg", the disk image a release ships, with the app and an Applications shortcut.
# Usage: ./bundle.sh [output folder]   (default: dist/)
#
# SIGN_IDENTITY picks the signature: unset or "-" signs ad hoc (runs on this Mac, can't
# update itself); a "Developer ID Application: …" identity from the keychain signs it for
# distribution, with the hardened runtime and a secure timestamp that notarization needs.
#
# TMDB_TOKEN, when set, is built into the server as MovieStream's TMDB key, for covers,
# titles and descriptions. Releases get it from the repository's TMDB_TOKEN secret.
set -eu
cd "$(dirname "$0")"
out="${1:-dist}"
app="$out/MovieStream.app"
dmg="$out/MovieStream.dmg"
# The app's version is Cargo.toml's; the updater compares it with the release tags.
version="$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)"
identity="${SIGN_IDENTITY:--}"

cargo build --release
(cd ../server && CGO_ENABLED=0 go build -trimpath \
  -ldflags="-s -w -X main.builtInTMDBToken=${TMDB_TOKEN:-}" -o "../desktop/target/release/moviestream" .)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp target/release/moviestream-app "$app/Contents/MacOS/"
cp target/release/moviestream "$app/Contents/MacOS/"
# The icon comes from icon/make-icon.swift; run it again after changing the drawing.
cp icon/MovieStream.icns "$app/Contents/Resources/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MovieStream</string>
  <key>CFBundleDisplayName</key><string>MovieStream</string>
  <key>CFBundleIdentifier</key><string>dev.moviestream.desktop</string>
  <key>CFBundleIconFile</key><string>MovieStream</string>
  <key>CFBundleExecutable</key><string>moviestream-app</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- The player and trailer windows load from the app's own server, over plain HTTP. -->
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key><string>MovieStream shares your movies with Apple TVs on your network.</string>
</dict>
</plist>
PLIST
# Sign the server inside first, then the app around it.
if [ "$identity" = "-" ]; then
  codesign --force --sign - "$app/Contents/MacOS/moviestream"
  codesign --force --sign - "$app"
else
  codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/moviestream"
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
fi
codesign --verify --deep --strict "$app"

# The disk image: drag the app onto the Applications shortcut to install.
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/MovieStream.app"
ln -s /Applications "$staging/Applications"
rm -f "$dmg"
hdiutil create -quiet -volname MovieStream -srcfolder "$staging" -fs HFS+ -format UDZO "$dmg"
if [ "$identity" != "-" ]; then
  codesign --force --timestamp --sign "$identity" "$dmg"
fi
echo "Built $app and $dmg ($version, signed by: $identity)"
