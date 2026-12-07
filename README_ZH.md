# Voxlet

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-007AFF?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-M1%20%E2%80%93%20M4-333333?logo=apple&logoColor=white)](#系统要求)
[![Swift](https://img.shields.io/badge/Swift-5-F05138?logo=swift&logoColor=white)](Package.swift)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/neilwanglx-boop/Voxlet?label=Release&color=6E56CF)](https://github.com/neilwanglx-boop/Voxlet/releases/latest)

[English](README.md)

Voxlet 是一个以**千问云端 API**为主、保留 **Whisper 本地离线备选**的 macOS 语音输入工具：按住快捷键说话，松开后文字自动输入到当前光标所在的任何应用。

- **千问云端（默认）**：调用阿里云百炼（默认 `qwen-audio-3.1-asr-flash`），支持实时流式边说边显示、语言提示与热词权重，无需下载本地模型、零额外磁盘与内存占用。
- **Whisper（离线备选）**：基于 [whisper.cpp](https://github.com/ggml-org/whisper.cpp) 在 Apple Silicon GPU 上运行离线识别，适合完全断网、嘈杂环境或高密度英文术语场景；支持在设置中一键清理本地模型释放空间。

## 为什么用 Voxlet？

- **说话天然比打字快，想到就能立刻说**：自然语速通常在 150–200 字/分左右，大约是日常打字速度（40–60 字/分）的 3 倍——哪怕打字很快，也很难追上开口说话的速度。更重要的是「想到即说」不打断思路，先把完整想法一口气说出来，口头禅、断句和错别字交给 Voxlet 自动整理。
- **不限软件与输入框，任何有光标的地方都能用**：不再受限于单个软件有没有自带语音按钮。无论是 Slack、微信、Teams、邮件、VS Code、Cursor、终端、Notion、浏览器表单还是各类 AI 对话框，只要有输入框，按住快捷键就能直接语音上屏。
- **无高昂订阅费，使用成本极低**：完全开源免费，无需每月支付动辄数十至上百元的会员订阅。直接接入你自己的阿里云百炼 / DeepSeek 原生 API，按量以人民币结算，重度使用成本也极低；切到 Whisper 本地离线模式更可做到零 API 费用。

| 对比项 | Voxlet | 订阅制商业工具（如 Wispr Flow） | macOS 系统自带听写 |
| --- | --- | --- | --- |
| **使用成本** | **开源免费**（按量人民币计费 / 离线零费用） | 约 ¥70–100+ / 月 | 免费 |
| **任意软件/输入框通用** | **支持** | 支持 | 支持 |
| **说话实时流式预览** | **支持**（千问流式） | 支持 | 部分支持 |
| **断网本地离线备选** | **支持**（`whisper.cpp` GPU） | 依赖云端为主 | 视系统语言包而定 |
| **说中文直接输出英文** | **支持**（按场景匹配语气） | 视方案而定 | 不支持 |
| **密钥与数据归属** | **自有 API Key · 历史纯本地** | 托管云端账号 | Apple 服务/本机 |

## 演示视频

https://github.com/user-attachments/assets/8ab1bd73-d5b0-4269-b3c7-e8676b4f6d07

![Voxlet Overlay](design/overlay-preview-zh.png)

<p>
  <img src="design/window-home-zh.png" alt="Voxlet Home" width="49%" />
  <img src="design/window-settings-zh.png" alt="Voxlet Settings" width="49%" />
</p>

## 核心功能

- **按住说话 & 免手持**：支持「右 Option ⌥」「右 Command ⌘」「Fn 🌐」；按住听写、快速按两下锁定免手持模式、`Esc` 取消，并带松键防抖与卡键看门狗。
- **实时录音浮窗**：屏幕底部胶囊浮窗，显示动态声波、千问流式实时识别预览、AI 校对状态和计时，不抢占当前输入焦点。
- **指定录音麦克风**：可在「设置 → 语音」固定使用内置麦克风或 USB 麦克风，避免蓝牙耳机切换 HFP 通话模式导致开头延迟和音质下降。
- **自动整理与词汇表**：
  - 规则清理：自动去口头禅（"嗯""呃""um""uh"）、时间规范（`3:00` → `3点`、`3:30` → `3点半`）。
  - 词汇与代码词条：支持参考词（如 `Kubernetes`、`macOS`）、代码自动匹配（如 `V09` 可匹配"V零九"，`PR1` 可匹配"P R one"），以及明确替换规则（`思维复 → Swift`）。
  - 从改动中学习 & 一键纠正（`⌃⌥V`）：通过辅助功能（含 Electron `AXManualAccessibility`）仅比对本次粘贴段落的后续修改，自动沉淀常错同音字或专有名词。
- **可选 AI 校对与中译英**：
  - **AI 校对中文**：支持千问、DeepSeek、OpenAI（可设失败自动切换），补全标点与修正同音错字，并内置防改写守卫确保不回答问题或篡改原意。
  - **说中文，输出英文**：按前台应用自动切换聊天/邮件语气，翻译失败时安全复制到剪贴板。
  - **Apple Intelligence 润色（可选）**：仅在 macOS 26+ 支持设备上使用本机 `SystemLanguageModel`。
- **完整双语界面**：支持中文 / English、浅色 / 深色 / 跟随系统、开机自启、菜单栏常驻、历史记录搜索、使用统计与失败录音一键重试。

## 隐私说明

- **本地 Whisper 模式**：音频识别完全在本机完成，录音不会离开你的 Mac。
- **千问云端模式**：音频通过 HTTPS / WSS 加密连接发送至你自己配置的阿里云百炼 API（支持中国内地北京、国际新加坡与自定义地址）。
- **文字后处理**：AI 校对与中译英仅发送识别出的文本，不上传音频。
- **密钥与数据**：所有 API 密钥存于系统钥匙串；历史记录与词汇表均保存在本机。

## 系统要求

- **系统版本**：macOS 14.0（Sonoma）及以上，Apple Silicon（M 系列芯片）
- **开发编译依赖**：Xcode Command Line Tools（`xcode-select --install`，无需完整 Xcode）

## 下载、编译与测试

### 快速下载（预编译安装包）

前往 [GitHub Releases 最新版本](https://github.com/neilwanglx-boop/Voxlet/releases/latest) 下载 `Voxlet-v0.1.0-macos-arm64.zip`，解压后将 `Voxlet.app` 拖入「应用程序」文件夹，并在首次打开前执行一次以下命令解除 Gatekeeper 隔离提示：

```bash
xattr -cr /Applications/Voxlet.app
```

### 从源码编译

1. 首次编译前下载 Apple Silicon 版 `whisper.framework`（约 7 MB，含 SHA-256 校验）：

```bash
scripts/fetch-whisper.sh
```

2. （可选）创建本地自签名证书，使重新编译后依然保留麦克风和辅助功能权限：

```bash
scripts/setup-signing.sh
```

3. 编译应用包（产物在 `build/Voxlet.app`）：

```bash
./build.sh
```

发布构建（不向 `Info.plist` 写入本机源码路径）：

```bash
RELEASE_BUILD=1 ./build.sh
```

4. 运行离线单元测试（无需 `whisper.framework`、无需联网、无需 API 密钥）：

```bash
scripts/run-tests.sh
```

### Gatekeeper 说明

GitHub Releases 预编译包未经过付费 Apple Developer ID 公证，首次打开需执行上方 `xattr -cr /Applications/Voxlet.app` 清除隔离属性；若按上面步骤本地跑 `./build.sh` 编译（约 30 秒），则不会触发任何系统拦截提示。

## Whisper 本地模型

切到 Whisper 后，可在「设置 → 语音」按需下载并校验（保存在 `~/Library/Application Support/VoiceInput/Models/`）：

| 模型 | 大小 | 说明 |
| --- | --- | --- |
| Large v3 Turbo（推荐） | 574 MB | 准确率与速度最均衡 |
| Large v3 Turbo 高精度 | 874 MB | 更高精度，占用更多磁盘与内存 |
| Small 轻量版 | 190 MB | 最快最省资源，英文表现好 |

不需要时可在「设置 → 通用 → 存储与隐私」一键清理全部本地模型文件。

## 常用开发调试命令

```bash
B=build/Voxlet.app/Contents/MacOS/Voxlet
$B --transcribe Support/benchmark.m4a --engine qwen-cloud --stream --vocab "Swift|macOS"
$B --transcribe Support/benchmark.m4a --engine whisper --model turbo --realtime
$B --clean "V零九的思维复，P R one" --vocab "V09|PR1|思维复 → Swift"
$B --qwen-model-selftest
$B --ai-services
$B --snapshot-window /tmp/snap --demo --english
```

完整 CLI 用法可执行 `$B --help` 查看。

## 代码结构

| 路径 | 职责 |
| --- | --- |
| `Sources/VoiceInput/main.swift` | 程序入口（GUI 启动或 CLI 调试模式） |
| `Sources/VoiceInput/AppDelegate.swift` | 听写生命周期、热键响应、状态栏菜单、重试失败录音 |
| `Sources/VoiceInput/AppModel.swift` | 共享状态与系统权限检查 |
| `Sources/VoiceInput/MainWindow.swift` | 主窗口导航与公共界面组件 |
| `Sources/VoiceInput/HomeView.swift` / `HistoryView.swift` / `VocabularyView.swift` | 首页引导与统计、历史记录、词汇表页面 |
| `Sources/VoiceInput/SettingsView.swift` / `SettingsComponents.swift` | 四分页设置页及模型/密钥表单组件 |
| `Sources/VoiceInput/Overlay.swift` | 底部悬浮声波与实时识别浮窗 |
| `Sources/VoiceInput/HotkeyMonitor.swift` | 全局修饰键监听与状态轮询 |
| `Sources/VoiceInput/SpeechEngine.swift` / `LocalSpeechEngine.swift` / `AudioInputDevice.swift` | 引擎协议、AudioQueue 低延迟录音、静音裁剪、麦克风设备枚举 |
| `Sources/VoiceInput/QwenCloudASREngine.swift` / `QwenStreamingSession.swift` | 千问云端 HTTP 识别与 WebSocket 实时流式会话 |
| `Sources/VoiceInput/DashScopeConfig.swift` / `CloudModelChecker.swift` | 百炼地域配置、模型列表过滤与新模型自动检测 |
| `Sources/VoiceInput/WhisperEngine.swift` / `ModelStore.swift` / `EngineUpdater.swift` | whisper.cpp 本地引擎、模型下载校验与运行库更新 |
| `Sources/VoiceInput/AIService.swift` / `TextPostProcessing.swift` / `TextInserter.swift` | 多服务文本校对/翻译、规则清洗、Apple Intelligence 润色、剪贴板保护粘贴 |
| `Sources/VoiceInput/FieldWatch.swift` / `CorrectionFinder.swift` / `CorrectionLearner.swift` | 输入框改动观察、拼音/拼写比对、自动加词与一键纠正（`⌃⌥V`） |
| `Sources/VoiceInput/Settings.swift` / `CommandLineTool.swift` | 持久化配置、双语 `L()` 宏函数、开发者 CLI 工具 |
| `Tests/VoxletTests.swift` / `scripts/run-tests.sh` | 离线纯逻辑单元测试与运行脚本 |

## 开源协议

基于 [MIT License](LICENSE) 开源。
