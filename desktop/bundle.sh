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
version="$(awk '/^MARKETING_VERSION/ { print $3 }' Version.xcconfig)"
version="${MOVIESTREAM_VERSION:-$version}"
identity="${SIGN_IDENTITY:--}"
build="$(pwd)/build/Swift"
mkdir -p "$out"
xcodebuild -quiet -project ../apple/MovieStream.xcodeproj -scheme Mac -configuration Release \
  -derivedDataPath "$build" -destination "platform=macOS,arch=$(uname -m)" \
  CODE_SIGNING_ALLOWED=NO MARKETING_VERSION="$version" build
product="$build/Build/Products/Release/MovieStream.app"
test "$(plutil -extract CFBundleShortVersionString raw "$product/Contents/Info.plist")" = "$version"
test -x "$product/Contents/MacOS/moviestream-server"
rm -rf "$app"
ditto "$product" "$app"
# Sign the server inside first, then the app around it.
if [ "$identity" = "-" ]; then
  codesign --force --sign - "$app/Contents/MacOS/moviestream-server"
  codesign --force --sign - "$app"
else
  codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/moviestream-server"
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
