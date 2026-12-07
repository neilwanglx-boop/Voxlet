#!/bin/bash
# Downloads the official prebuilt whisper.cpp framework and keeps only the Apple Silicon macOS
# slice as Vendor/whisper.framework. The archive's SHA-256 is checked against the value GitHub
# publishes for the release asset.
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="b5454"   # whisper.cpp v1.9.5
SHA256="e57f8c48933000acabc13bb913fbe82805d483a2deff692cc6738836bd92393b"
URL="https://github.com/ggml-org/whisper.cpp/releases/download/$TAG/whisper-$TAG-xcframework.zip"
DEST="Vendor/whisper.framework"

if [ -d "$DEST" ]; then
    echo "已存在：$DEST"
    exit 0
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/voiceinput-whisper.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

echo "下载 $URL"
curl -fL --progress-bar -o "$WORK/whisper.zip" "$URL"
echo "$SHA256  $WORK/whisper.zip" | shasum -a 256 -c -

mkdir -p "$WORK/unpacked"
ditto -x -k "$WORK/whisper.zip" "$WORK/unpacked"
FOUND="$(find "$WORK/unpacked" -path "*macos-arm64*/whisper.framework" -type d | head -1)"
[ -n "$FOUND" ] || { echo "压缩包里没有 macOS 版 whisper.framework"; exit 1; }

# The app is Apple Silicon only, so drop the Intel half of the universal binary.
lipo "$FOUND/Versions/A/whisper" -thin arm64 -output "$WORK/whisper-arm64"
mv "$WORK/whisper-arm64" "$FOUND/Versions/A/whisper"

mkdir -p Vendor
ditto "$FOUND" "$DEST"
echo "$TAG" > Vendor/whisper.version
echo "已安装：$DEST（whisper.cpp $TAG）"
