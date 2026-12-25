#!/bin/bash
# Xcode can request either a thin executable or a universal Mac app.
set -euo pipefail
out="$TARGET_BUILD_DIR/$EXECUTABLE_FOLDER_PATH/moviestream-server"
parts=()
for arch in $ARCHS; do
    part="$TARGET_TEMP_DIR/moviestream-server-$arch"
    python3 "$SRCROOT/../scripts/fetch-server.py" "$arch" "$part"
    lipo "$part" -verify_arch "$arch"
    parts+=("$part")
done
lipo -create "${parts[@]}" -output "$out"
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$out"
