#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sources=()
for file in apple/Mac/*.swift; do
    if [[ "$file" != */MovieStreamApp.swift ]]; then sources+=("$file"); fi
done
swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" \
    apple/Shared/*.swift tvos/Movies/{Model,MovieMetadata,Stores,PlaybackSession,StreamLoader}.swift "${sources[@]}" \
    desktop/Tests/Desktop.swift -o "$work/check"
export MOVIESTREAM_PROFILE="$work/profile"
mkdir -p "$MOVIESTREAM_PROFILE"
"$work/check"
if [[ "${1:-}" == "--integration" ]]; then
    export MOVIESTREAM_SERVER="$work/moviestream-server" TMDB_TOKEN=""
    python3 scripts/fetch-server.py "$(uname -m)" "$MOVIESTREAM_SERVER"
    scripts/build-media.sh "$(uname -m)"
    cp "build/media/$(uname -m)/"{ffmpeg,ffprobe} "$work/"
    mkdir -p "$work/media"
    "$work/ffmpeg" -loglevel error -f lavfi -i testsrc2=size=480x270:rate=15 -t 90 -c:v libx264 \
        -preset ultrafast -movflags faststart "$work/media/Horizon (2026).mp4"
    cp assets/horizon.jpg "$work/media/Horizon (2026).jpg"
    cp "$work/media/Horizon (2026).mp4" "$work/media/River S01E01.mp4"
    cp "$work/media/Horizon (2026).mp4" "$work/media/River S01E02.mp4"
    python3 -c 'import json,socket,sys
s=socket.socket()
s.bind(("127.0.0.1",0))
json.dump({"port":s.getsockname()[1]},open(sys.argv[1],"w"))' "$MOVIESTREAM_PROFILE/settings.json"
    PATH=/usr/bin:/bin "$work/check" "$work/media"
fi
