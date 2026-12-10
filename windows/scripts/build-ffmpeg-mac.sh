#!/bin/bash
set -euo pipefail

# Usage: windows/scripts/build-ffmpeg-mac.sh <arm64|x86_64> <minimum macOS>
# Builds static LGPL FFmpeg libraries for one Mac architecture with only system dependencies, so the app bundle needs
# no FFmpeg installed. Prints the install prefix; point PKG_CONFIG_LIBDIR at its lib/pkgconfig. Reuses a finished build.

ARCH="$1"
MINIMUM="$2"
VERSION="9.1"
WINDOWS="$(cd "$(dirname "$0")/.." && pwd)"
PREFIX="$WINDOWS/src-tauri/target/ffmpeg-$VERSION-$ARCH-$MINIMUM"

if [ -f "$PREFIX/lib/pkgconfig/libavcodec.pc" ]; then
  echo "$PREFIX"
  exit 0
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/videro-ffmpeg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

git -c advice.detachedHead=false clone --quiet --depth 1 -b "n$VERSION" https://github.com/FFmpeg/FFmpeg "$WORK/src" >&2
SDK="$(xcrun --sdk macosx --show-sdk-path)"
FLAGS="-arch $ARCH -isysroot $SDK -mmacosx-version-min=$MINIMUM"

# --disable-autodetect keeps Homebrew's libraries, built for this Mac only, out of the build.
(
  cd "$WORK/src"
  ./configure --prefix="$WORK/install" \
    --enable-cross-compile --arch="$ARCH" --target-os=darwin --cc=clang \
    --extra-cflags="$FLAGS" --extra-ldflags="$FLAGS" \
    --enable-static --disable-shared --disable-programs --disable-doc --disable-debug \
    --disable-autodetect --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-bzlib --enable-iconv
  make -j"$(sysctl -n hw.ncpu)"
  make install
) >&2

mkdir -p "$(dirname "$PREFIX")"
rm -rf "$PREFIX"
mv "$WORK/install" "$PREFIX"
sed -i '' "s|$WORK/install|$PREFIX|g" "$PREFIX"/lib/pkgconfig/*.pc
echo "$PREFIX"
