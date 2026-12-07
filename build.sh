#!/bin/bash
# Builds build/Voxlet.app (release, signed). Needs only the Xcode Command Line Tools.
# The in-app engine updater reuses this script with two overrides:
#   WHISPER_FRAMEWORK=/path/to/whisper.framework  (default: Vendor/whisper.framework)
#   OUTPUT_APP=/path/to/Voxlet.app                (default: build/Voxlet.app)
set -euo pipefail
cd "$(dirname "$0")"

APP="${OUTPUT_APP:-build/Voxlet.app}"
WHISPER="${WHISPER_FRAMEWORK:-Vendor/whisper.framework}"
WHISPER_VERSION="$(cat "$(dirname "$WHISPER")/whisper.version" 2>/dev/null || echo unknown)"
mkdir -p "$(dirname "$APP")"
if [ "$(dirname "$APP")" = "build" ]; then
    touch "build/.metadata_never_index"
fi

if [ ! -d "$WHISPER" ]; then
    echo "缺少 $WHISPER，请先运行 scripts/fetch-whisper.sh"
    exit 1
fi

# Assemble and sign outside the project: iCloud Drive keeps adding Finder attributes to bundles
# in a synced folder, and codesign refuses a bundle that has them. Once signed, they're harmless.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/voiceinput-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
touch "$STAGE/.metadata_never_index"
BIN="$STAGE/Voxlet"
STAGED="$STAGE/Voxlet.app"

swiftc -O -swift-version 5 \
    -target arm64-apple-macos14.0 \
    -module-name VoiceInput \
    -module-cache-path "${TMPDIR:-/tmp}/voiceinput-module-cache" \
    -F "$(dirname "$WHISPER")" -framework whisper \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Sources/VoiceInput/*.swift \
    -o "$BIN"

mkdir -p "$STAGED/Contents/MacOS" "$STAGED/Contents/Resources" "$STAGED/Contents/Frameworks"
cp -X "$BIN" "$STAGED/Contents/MacOS/Voxlet"
cp -X Support/Info.plist "$STAGED/Contents/Info.plist"
cp -X Support/AppIcon.icns "$STAGED/Contents/Resources/AppIcon.icns"
cp -X Support/benchmark.m4a "$STAGED/Contents/Resources/benchmark.m4a"
ditto --noextattr "$WHISPER" "$STAGED/Contents/Frameworks/whisper.framework"
# Lets the app find its own source (for engine updates) and know which engine it was built with.
if [ "${RELEASE_BUILD:-0}" != "1" ]; then
    plutil -replace VIProjectPath -string "$PWD" "$STAGED/Contents/Info.plist"
fi
plutil -replace VIWhisperVersion -string "$WHISPER_VERSION" "$STAGED/Contents/Info.plist"
xattr -cr "$STAGED"

# A stable identity keeps macOS permissions across rebuilds; ad-hoc signing loses them every time.
IDENTITY="VoiceInput Local Signing"
if ! security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    echo "提示：未找到签名证书，使用临时签名。运行 scripts/setup-signing.sh 后，重新编译就不用重新授权。"
    IDENTITY="-"
fi
codesign --force --sign "$IDENTITY" "$STAGED/Contents/Frameworks/whisper.framework"
codesign --force --sign "$IDENTITY" --identifier local.voiceinput.app "$STAGED"

rm -rf "$APP"
ditto "$STAGED" "$APP"
echo "Built $APP"
