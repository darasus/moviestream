#!/bin/bash
# Build the standalone ffmpeg and ffprobe programs. Run from a checkout or
# from the extracted MovieStream-media-source.tar.gz release asset.
set -euo pipefail
cd "$(dirname "$0")/.."
target="${1:?expected arm64, x86_64 or windows-x64}"
case "$target" in arm64|x86_64|windows-x64) ;; *) exit 2 ;; esac
out="$PWD/build/media/$target"
mkdir -p "$out" build/downloads
checksum() { shasum -a 256 "$1" | cut -d' ' -f1; }
recipe=$(checksum scripts/build-media.sh)
ext=""
if [[ $target == windows-x64 ]]; then ext=.exe; fi
if [[ -f "$out/recipe" && $(cat "$out/recipe") == "$recipe" &&
      -s "$out/ffmpeg$ext" && -s "$out/ffprobe$ext" && -s "$out/COPYING.GPLv2" ]]; then
    exit 0
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fetch() {
    local file="build/downloads/$1"
    if [[ ! -f $file || $(checksum "$file") != "$2" ]]; then
        curl --fail --location --silent --show-error --retry 3 --proto '=https' -o "$work/$1" "$3"
        [[ $(checksum "$work/$1") == "$2" ]] || { echo "SHA-256 mismatch for $1" >&2; exit 1; }
        mv "$work/$1" "$file"
    fi
    tar -xf "$file" -C "$work"
}

revision=31e19f92f00c7003fa115047ce50978bc98c3a0d
fetch ffmpeg-9.1.tar.xz 1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433 \
    https://ffmpeg.org/releases/ffmpeg-9.1.tar.xz
fetch "x264-$revision.tar.gz" d053c9d86988d6bc78237ca5205865c5ddf99c98ef4cd9927eec8f6d388f6dd9 \
    "https://codeload.github.com/mirror/x264/tar.gz/$revision"
fetch zlib-1.3.2.tar.gz bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16 \
    https://zlib.net/fossils/zlib-1.3.2.tar.gz

# Ship the exact unmodified sources and the recipe alongside the installers.
tar -czf "$out/MovieStream-media-source.tar.gz" scripts/build-media.sh \
    build/downloads/{ffmpeg-9.1.tar.xz,x264-$revision.tar.gz,zlib-1.3.2.tar.gz}

jobs=$(getconf _NPROCESSORS_ONLN || echo 4)
prefix="$work/local"
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig" PKG_CONFIG_PATH=""
cd "$work"
if [[ $target == windows-x64 ]]; then
    cross=x86_64-w64-mingw32-
    make -s -j"$jobs" -C zlib-1.3.2 -f win32/Makefile.gcc PREFIX="$cross" libz.a
    mkdir -p "$prefix/include" "$prefix/lib"
    cp zlib-1.3.2/{zlib.h,zconf.h} "$prefix/include/"
    cp zlib-1.3.2/libz.a "$prefix/lib/"
    xflags=(--host=x86_64-w64-mingw32 --cross-prefix="$cross")
    flags=(--target-os=mingw32 --arch=x86_64 --cross-prefix="$cross" --enable-cross-compile
           --extra-cflags="-I$prefix/include" --extra-ldflags="-static -L$prefix/lib" --enable-w32threads)
else
    export MACOSX_DEPLOYMENT_TARGET=13.0
    export CC="clang -arch $target"
    xflags=(--host="$target-apple-darwin")
    flags=(--target-os=darwin --arch="$target" --cc="$CC" --enable-cross-compile
           --enable-pthreads --enable-videotoolbox --enable-audiotoolbox)
fi

cd "x264-$revision"
./configure --prefix="$prefix" --enable-static --disable-cli --disable-opencl "${xflags[@]}"
make -s -j"$jobs" install-lib-static
cd "$work/ffmpeg-9.1"
./configure --disable-autodetect --disable-shared --enable-static --disable-doc --disable-debug \
    --disable-ffplay --disable-network --enable-zlib --enable-gpl --enable-libx264 \
    --pkg-config=pkg-config --pkg-config-flags=--static "${flags[@]}"
make -s -j"$jobs" "ffmpeg$ext" "ffprobe$ext"
cp "ffmpeg$ext" "ffprobe$ext" COPYING.GPLv2 "$out/"
echo "$recipe" > "$out/recipe"
