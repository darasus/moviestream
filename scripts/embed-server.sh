#!/bin/bash
# Xcode can request either thin executables or a universal Mac app.
set -euo pipefail
root="$SRCROOT/.."
bin="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH"
resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
mkdir -p "$resources"
for arch in $ARCHS; do
    python3 "$root/scripts/fetch-server.py" "$arch" "$TARGET_TEMP_DIR/moviestream-server-$arch"
    "$root/scripts/build-media.sh" "$arch"
    cp "$root/build/media/$arch/COPYING.GPLv2" "$resources/"
    for tool in ffmpeg ffprobe; do
        cp "$root/build/media/$arch/$tool" "$TARGET_TEMP_DIR/$tool-$arch"
    done
done
cp "$root/scripts/media-tools.txt" "$resources/"
for tool in moviestream-server ffmpeg ffprobe; do
    parts=()
    for arch in $ARCHS; do
        part="$TARGET_TEMP_DIR/$tool-$arch"
        lipo "$part" -verify_arch "$arch"
        parts+=("$part")
    done
    lipo -create "${parts[@]}" -output "$bin/$tool"
    codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$bin/$tool"
done
