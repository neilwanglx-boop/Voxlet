# Voxlet

[中文文档](README.md)

Voxlet is a macOS hold-to-talk dictation utility powered primarily by **Alibaba DashScope (Qwen Cloud ASR)** with an optional **on-device Whisper (whisper.cpp)** offline backup. Hold your hotkey, speak, and release — your words are automatically pasted into whichever app has focus.

![Voxlet Overlay](design/overlay-preview.png)

<p>
  <img src="design/window-home.png" alt="Voxlet Home" width="49%" />
  <img src="design/window-settings.png" alt="Voxlet Settings" width="49%" />
</p>

## Features

- **Cloud-first, offline-ready**: Defaults to `qwen-audio-3.1-asr-flash` with duplex WebSocket live streaming, language hints, and vocabulary hotwords — zero local model disk/RAM overhead. Switch to local `whisper.cpp` anytime for offline dictation, with one-click disk cleanup in Settings.
- **Hold-to-talk & hands-free**: Supports Right Option `⌥`, Right Command `⌘`, or `Fn 🌐`; double-tap to lock hands-free mode, `Esc` to cancel, with release-buffer tuning and stuck-key watchdog.
- **Floating status pill**: Shows an animated waveform, live streaming transcription preview, AI proofreading status, and timer without stealing window focus.
- **Dedicated microphone selector**: Pin a built-in or USB microphone in **Settings → Speech** to avoid Bluetooth HFP switching latency and audio degradation.
- **Vocabulary, code tokens & learning from edits**: Automatic filler removal, Chinese time normalization, custom replacement rules, automatic code token matching (e.g., `V09`, `PR1`), optional learn-from-edits via Accessibility, and one-key selection fix (`⌃⌥V`).
- **Optional AI proofreading & CN→EN translation**: Supports Qwen, DeepSeek, and OpenAI (with automatic failover and an anti-rewrite guard), plus optional on-device Apple Intelligence rewriting on macOS 26+.
- **Full Chinese / English UI**: Switch UI language, Light/Dark/System appearance, Dock visibility, and Launch at Login instantly.

## Privacy

- **Local Whisper engine**: Speech recognition runs strictly on your Mac; audio never leaves your device.
- **Qwen Cloud engine**: Audio is transmitted over encrypted HTTPS / WSS connections only to the Alibaba DashScope API key and region you configure.
- **Text post-processing**: AI proofreading and translation send recognized text only, never audio.
- **Storage**: API keys are stored in macOS Keychain; dictation history and vocabulary remain strictly local.

## Requirements

- macOS 14.0 (Sonoma) or later on Apple Silicon
- Xcode Command Line Tools (`xcode-select --install`; full Xcode is not required)

## Build & Test

1. Download the prebuilt Apple Silicon `whisper.framework` (verified via SHA-256):

```bash
scripts/fetch-whisper.sh
```

2. (Optional) Create a local self-signed certificate so Microphone and Accessibility permissions persist across rebuilds:

```bash
scripts/setup-signing.sh
```

3. Build `build/Voxlet.app`:

```bash
./build.sh
```

For clean distribution builds (omitting your local workspace path from `Info.plist`):

```bash
RELEASE_BUILD=1 ./build.sh
```

4. Run the offline unit test suite (requires no `whisper.framework`, network access, or API keys):

```bash
scripts/run-tests.sh
```

## Prebuilt Releases & Gatekeeper

If you download a prebuilt `.zip` / `.dmg` from GitHub Releases without Apple Developer ID notarization, macOS Gatekeeper may block the first launch. Clear the quarantine attribute after moving it to `/Applications`, or build locally with `./build.sh` (~30 s, no Gatekeeper prompt):

```bash
xattr -cr /Applications/Voxlet.app
```

## License

Released under the [MIT License](LICENSE).
