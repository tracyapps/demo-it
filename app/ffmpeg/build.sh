#!/bin/bash
# Makes the copy of FFmpeg that goes inside demo it: app/ffmpeg/bin/ffmpeg, for Apple silicon and Intel.
# Run it once on a new Mac, and again when the version below changes. It takes a few minutes and needs only
# Xcode's command line tools.
#
# License: this is an LGPL build. Don't add --enable-gpl, --enable-nonfree or x264: demo it would then have to
# follow the GPL. Video is encoded by macOS (VideoToolbox). See app/Licenses/FFmpeg.txt.
set -euo pipefail

version="n8.1.4"
commit="b591b1fc0f69af869a2462963b96ef8aeeb456b6"

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/demo-it-ffmpeg.XXXXXX")"
trap 'rm -rf "$work"' EXIT

git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$version" https://github.com/FFmpeg/FFmpeg.git "$work/source"
found="$(git -C "$work/source" rev-parse HEAD)"
if [[ "$found" != "$commit" ]]; then
    echo "error: $version is $found, not the expected $commit." >&2
    exit 1
fi

for arch in arm64 x86_64; do
    mkdir "$work/$arch"
    cd "$work/$arch"
    # Everything demo it reads is on by default. Only the parts that write files are picked by hand.
    # x86 assembly would need another tool (nasm), so Intel goes without.
    "$work/source/configure" --quiet --enable-cross-compile --target-os=darwin --arch="$arch" --cc="xcrun clang" \
        --extra-cflags="-arch $arch -mmacosx-version-min=26.0" --extra-ldflags="-arch $arch -mmacosx-version-min=26.0" \
        --disable-x86asm --disable-autodetect --enable-videotoolbox --enable-audiotoolbox --enable-zlib \
        --disable-network --disable-doc --disable-debug --disable-ffplay --disable-ffprobe --disable-avdevice \
        --disable-encoders --enable-encoder=h264_videotoolbox,prores_ks,aac,png \
        --disable-muxers --enable-muxer=mov,mp4,ipod,null
    make -s -j"$(sysctl -n hw.ncpu)" ffmpeg
done

mkdir -p "$here/bin"
lipo -create "$work/arm64/ffmpeg" "$work/x86_64/ffmpeg" -output "$work/ffmpeg"
strip "$work/ffmpeg"
# Signed here so it runs on Apple silicon; the app's build signs it again with the app's identity.
codesign --force --options runtime --identifier app.expdesign.demo-it.ffmpeg --sign - "$work/ffmpeg"
"$work/ffmpeg" -hide_banner -L | grep -q "GNU Lesser General Public" || { echo "error: this isn't an LGPL build." >&2; exit 1; }
if otool -L "$work/ffmpeg" | grep -E "/opt/homebrew|/usr/local"; then
    echo "error: this build needs files from Homebrew, so it wouldn't run on another Mac." >&2
    exit 1
fi
mv "$work/ffmpeg" "$here/bin/ffmpeg"
echo "Made $here/bin/ffmpeg ($version, $(lipo -archs "$here/bin/ffmpeg"), $(du -h "$here/bin/ffmpeg" | cut -f1 | tr -d ' '))"
