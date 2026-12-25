#!/bin/bash
# Isolated iOS playback check using a silent, synthetic test video.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SIMULATOR_UDID:?Set SIMULATOR_UDID to an available iPhone or iPad simulator}"
work=$(mktemp -d)
cleanup() {
  if [[ -n ${pid:-} ]]; then
    kill -INT "$pid" 2>/dev/null || true
    wait "$pid" || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
mkdir "$work/media"
ffmpeg -loglevel error -f lavfi -i testsrc2=size=480x270:rate=15 -t 90 \
  -c:v libx264 -preset ultrafast -movflags faststart "$work/media/Horizon (2026).mp4"
python3 scripts/fetch-server.py "$(uname -m)" "$work/server"
TMDB_TOKEN="" "$work/server" -loopback -report-ready -port 18765 -name "MovieStream QA" \
  -data "$work/data" -cache "$work/cache" "$work/media" > "$work/ready" &
pid=$!
for ((i=0;i<100;i++)); do
  kill -0 "$pid"
  if grep -q '^18765 127.0.0.1$' "$work/ready"; then break; fi
  sleep 0.1
done
grep -q '^18765 127.0.0.1$' "$work/ready"
api=http://127.0.0.1:18765/api/movies
id=$(curl -fsS "$api" | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["id"])')
curl -fsS -X PUT -H 'Content-Type: application/json' -d '{"position":20,"duration":90}' \
  "$api/$id/progress" > /dev/null
xcodebuild test -quiet -project apple/MovieStream.xcodeproj -scheme iOS \
  -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" -parallel-testing-enabled NO "$@"
curl -fsS "$api/$id" | python3 -c 'import json,sys; assert json.load(sys.stdin)["position"] > 20, "Playback failed to advance"'
echo "iOS resumed playback and saved the new position."
