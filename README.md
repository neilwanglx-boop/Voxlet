# Voxlet

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%20%E2%80%93%20M4-333333?logo=apple&logoColor=white)](#requirements)
[![Swift](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/neilwanglx-boop/Voxlet?label=Release&color=6E56CF)](https://github.com/neilwanglx-boop/Voxlet/releases/latest)

[中文文档](README_ZH.md)

Voxlet is a macOS hold-to-talk dictation app powered primarily by **Alibaba DashScope (Qwen Cloud ASR)** with an optional **on-device Whisper (whisper.cpp)** offline backup. Hold your hotkey, speak, and release — your words are automatically typed into whichever app has focus.

- **Qwen Cloud (Default)**: Connects to Alibaba DashScope (defaulting to `qwen-audio-3.1-asr-flash`) with real-time duplex WebSocket streaming, language hints, and vocabulary hotword weights — zero local model disk or RAM footprint.
- **Whisper (Offline Backup)**: Runs [whisper.cpp](https://github.com/ggml-org/whisper.cpp) locally on Apple Silicon GPU for air-gapped offline dictation, noisy environments, or English-heavy technical jargon, with one-click local storage cleanup in Settings.

## Why Voxlet?

- **Speak faster than you type — capture thoughts in flow**: Natural speech (~150–200 words/chars per minute) is roughly 3× faster than typical typing (40–60/min). Even fast typists rarely outpace natural speech — and talking lets you get raw thoughts out the instant they appear, without losing momentum to spelling, punctuation, or backspacing.
- **Works in any text box, anywhere on macOS**: Zero lock-in to apps that have built-in voice buttons. Slack, WeChat, Teams, Mail, Outlook, VS Code, Cursor, Terminal, Notion, browser forms, or AI chat boxes — anywhere your cursor can type, holding your hotkey dictates straight into it.
- **Ultra-low cost, no subscription (BYOK)**: Skip recurring $10–15/month SaaS fees. Voxlet is free and open source — bring your own Alibaba DashScope / DeepSeek API key and pay tiny native pay-as-you-go rates (billed in CNY, pennies per day even for heavy use), or switch to local Whisper for completely free offline dictation.

| Feature | Voxlet | Paid Subscriptions (e.g. Wispr Flow) | macOS Built-in Dictation |
| --- | --- | --- | --- |
| **Cost** | **Free & Open Source** (tiny BYOK API or \$0 offline) | \$10–15 / month | Free |
| **Works in any app / text box** | **Yes** | Yes | Yes |
| **Live streaming preview** | **Yes** (Qwen Cloud) | Yes | Partial |
| **100% offline backup** | **Yes** (`whisper.cpp` GPU) | Limited / Cloud-first | OS-dependent |
| **Speak Chinese → Type English** | **Yes** (auto app tone) | Varies | No |
| **Direct native CN/EN APIs** | **DashScope / DeepSeek / OpenAI** | Managed cloud | Apple servers / on-device |

## Demo

https://github.com/user-attachments/assets/8ab1bd73-d5b0-4269-b3c7-e8676b4f6d07

![Voxlet Overlay](design/overlay-preview.png)

<p>
  <img src="design/window-home.png" alt="Voxlet Home" width="49%" />
  <img src="design/window-settings.png" alt="Voxlet Settings" width="49%" />
</p>

## Features

- **Hold-to-Talk & Hands-Free**: Supports Right Option `⌥`, Right Command `⌘`, or `Fn 🌐`. Hold to dictate, double-tap to lock hands-free mode, press `Esc` to cancel, backed by release-buffer padding and a stuck-key watchdog.
- **Floating Status Pill**: Compact bottom-of-screen overlay showing an animated waveform, live streaming transcription preview, AI proofreading status, and recording timer without stealing focus.
- **Dedicated Microphone Selector**: Pin a built-in or USB microphone under **Settings → Speech** to avoid Bluetooth HFP profile switching latency and audio degradation.
- **Clean-Up, Vocabulary & Learning from Edits**:
  - Automatic filler-word removal and Chinese time normalization (`3:00` → `3点`, `3:30` → `3点半`).
  - Vocabulary hints, exact replacement rules (`思维复 → Swift`), and automatic code-token matching (e.g., `V09`, `PR1`).
  - Optional Learn-from-Edits via Accessibility (including Electron `AXManualAccessibility`) and one-key selection fix (`⌃⌥V`).
- **Optional AI Proofreading & CN→EN Translation**:
  - **Chinese AI Proofreading**: Supports Qwen, DeepSeek (`deepseek-flash` / `deepseek-v4-pro` / custom), and OpenAI with automatic provider failover and an anti-rewrite guard.
  - **Speak Chinese, Type English**: Adjusts tone automatically based on the active app (chat vs. email); copies the Chinese original to the clipboard on translation failure.
  - **Apple Intelligence Rewriting (Optional)**: Runs on-device via `SystemLanguageModel` on supported macOS 26+ Macs.
- **Bilingual UI & Quality-of-Life**: Full English / Chinese UI switching, Light / Dark / System appearance, Launch at Login, menu bar mode, searchable history, time-saved stats, and one-click retry for failed dictations.

## Privacy

- **Local Whisper engine**: Speech recognition runs strictly on your Mac; audio never leaves your device.
- **Qwen Cloud engine**: Audio is transmitted over encrypted HTTPS / WSS connections only to the Alibaba DashScope API key and region you configure (Mainland China Beijing, International Singapore, or custom URL).
- **Text post-processing**: AI proofreading and translation send recognized text only, never audio.
- **Storage**: API keys are stored in macOS Keychain; dictation history and vocabulary stay strictly local.

## Requirements

- **OS & Hardware**: macOS 14.0 (Sonoma) or later on Apple Silicon
- **Build Tools**: Xcode Command Line Tools (`xcode-select --install`; full Xcode is not required)

## Download, Build & Test

### Quick Download (Prebuilt App)

Download `Voxlet-v0.1.0-macos-arm64.zip` from the [Latest GitHub Release](https://github.com/neilwanglx-boop/Voxlet/releases/latest), unzip it, move `Voxlet.app` to `/Applications`, and clear macOS Gatekeeper quarantine before first launch:

```bash
xattr -cr /Applications/Voxlet.app
```

### Build from Source

1. Download the prebuilt Apple Silicon `whisper.framework` (~7 MB, SHA-256 verified):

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

### Gatekeeper Note

Because GitHub Release builds use self-signing rather than paid Apple Developer ID notarization, macOS Gatekeeper blocks the first launch of downloaded `.zip` archives unless you run `xattr -cr /Applications/Voxlet.app` (or build locally with `./build.sh` in ~30 s, which triggers no Gatekeeper prompt).

## Whisper Local Models

When switching to Whisper, you can download and SHA-256-verify models on demand in **Settings → Speech** (stored in `~/Library/Application Support/VoiceInput/Models/`):

| Model | Size | Notes |
| --- | --- | --- |
| Large v3 Turbo (Recommended) | 574 MB | Best balance of speed and accuracy |
| Large v3 Turbo High | 874 MB | Slightly higher precision; uses more disk & RAM |
| Small | 190 MB | Fastest and lightest; strong for English |

Clear all downloaded local models anytime via **Settings → General → Storage & privacy**.

## Useful CLI Commands

```bash
B=build/Voxlet.app/Contents/MacOS/Voxlet
$B --transcribe Support/benchmark.m4a --engine qwen-cloud --stream --vocab "Swift|macOS"
$B --transcribe Support/benchmark.m4a --engine whisper --model turbo --realtime
$B --clean "V零九的思维复，P R one" --vocab "V09|PR1|思维复 → Swift"
$B --qwen-model-selftest
$B --ai-services
$B --snapshot-window /tmp/snap --demo --english
```

Run `$B --help` for the full list of CLI commands.

## Project Structure

| Path | Role |
| --- | --- |
| `Sources/VoiceInput/main.swift` | Entry point (GUI launch or CLI tools) |
| `Sources/VoiceInput/AppDelegate.swift` | Dictation lifecycle, hotkeys, menu bar item, failed-recording retry |
| `Sources/VoiceInput/AppModel.swift` | Shared observable state and system permission checks |
| `Sources/VoiceInput/MainWindow.swift` | Main window navigation and shared UI components |
| `Sources/VoiceInput/HomeView.swift` / `HistoryView.swift` / `VocabularyView.swift` | Home onboarding & stats, history log, and vocabulary editor |
| `Sources/VoiceInput/SettingsView.swift` / `SettingsComponents.swift` | Four-tab Settings UI and model/API-key pickers |
| `Sources/VoiceInput/Overlay.swift` | Floating waveform and live preview pill |
| `Sources/VoiceInput/HotkeyMonitor.swift` | Global modifier-key listener and state polling |
| `Sources/VoiceInput/SpeechEngine.swift` / `LocalSpeechEngine.swift` / `AudioInputDevice.swift` | Engine protocol, low-latency AudioQueue capture, silence trimming, mic enumeration |
| `Sources/VoiceInput/QwenCloudASREngine.swift` / `QwenStreamingSession.swift` | Qwen Cloud HTTP transcription and duplex WebSocket live streaming |
| `Sources/VoiceInput/DashScopeConfig.swift` / `CloudModelChecker.swift` | DashScope endpoints, model filtering, and daily new-model checker |
| `Sources/VoiceInput/WhisperEngine.swift` / `ModelStore.swift` / `EngineUpdater.swift` | Local whisper.cpp engine, verified model downloads, and runtime updater |
| `Sources/VoiceInput/AIService.swift` / `TextPostProcessing.swift` / `TextInserter.swift` | Multi-provider proofreading/translation, rule clean-up, Apple Intelligence polish, clipboard-safe paste |
| `Sources/VoiceInput/FieldWatch.swift` / `CorrectionFinder.swift` / `CorrectionLearner.swift` | Post-paste edit tracking, pinyin/spelling diffing, auto-learning, and `⌃⌥V` fix |
| `Sources/VoiceInput/Settings.swift` / `CommandLineTool.swift` | Persisted preferences, `L()` bilingual helper, and developer CLI |
| `Tests/VoxletTests.swift` / `scripts/run-tests.sh` | Offline pure-logic unit tests and runner script |

## License

Released under the [MIT License](LICENSE).
