#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

WORK="$(mktemp -d "${TMPDIR:-/tmp}/voxlet-tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

BIN="$WORK/VoxletTests"

swiftc -O -swift-version 5 \
    -target arm64-apple-macos14.0 \
    -module-name VoxletTests \
    -module-cache-path "${TMPDIR:-/tmp}/voiceinput-module-cache" \
    Tests/VoxletTests.swift \
    Sources/VoiceInput/TextPostProcessing.swift \
    Sources/VoiceInput/DashScopeConfig.swift \
    Sources/VoiceInput/SpeechEngine.swift \
    Sources/VoiceInput/AIService.swift \
    Sources/VoiceInput/CorrectionFinder.swift \
    Sources/VoiceInput/LocalSpeechEngine.swift \
    Sources/VoiceInput/QwenCloudASREngine.swift \
    Sources/VoiceInput/QwenStreamingSession.swift \
    Sources/VoiceInput/Settings.swift \
    Sources/VoiceInput/ModelStore.swift \
    -o "$BIN"

"$BIN"
