import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    @ObservedObject var modelStore: ModelStore
    @ObservedObject var engineUpdater: EngineUpdater
    @ObservedObject var cloudModelChecker: CloudModelChecker
    @ViewState private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @ViewState private var launchNote: String?
    @ViewState private var confirmingClear = false
    @ViewState private var confirmingClearModels = false
    @ViewState private var inputDevices: [AudioInputDevice] = AudioInputDevices.available()

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $model.settingsTab) {
                ForEach(SettingsTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 6)

            Form {
                switch model.settingsTab {
                case .speech: speechTab
                case .textAI: textAITab
                case .api: apiTab
                case .general: generalTab
                }
            }
            .formStyle(.grouped)
        }
        .navigationTitle(L("设置", "Settings"))
        .onAppear { inputDevices = AudioInputDevices.available() }
        .confirmationDialog(L("清空全部历史记录？", "Clear all history?"), isPresented: $confirmingClear) {
            Button(L("清空", "Clear"), role: .destructive) { settings.clearHistory() }
        } message: {
            Text(L("此操作无法撤销，统计数据会保留。", "This can't be undone. Your stats are kept."))
        }
        .confirmationDialog(L("清理已下载的本地模型？", "Clear downloaded local models?"), isPresented: $confirmingClearModels) {
            Button(L("清理", "Clear"), role: .destructive) { modelStore.deleteAllLocalModels() }
        } message: {
            Text(L("这会删除保存在本机的所有离线语音模型文件（当前约 \(modelStore.localModelsSizeText)），释放硬盘空间。之后需要时可随时重新下载。",
                   "This removes all downloaded offline speech model files (currently \(modelStore.localModelsSizeText)) to free disk space. You can download them again anytime."))
        }
    }

    // MARK: - Tab 1: Speech

    @ViewBuilder
    private var speechTab: some View {
        Section(L("听写", "Dictation")) {
            Picker(selection: $settings.engine) {
                ForEach(RecognitionEngine.allCases) { Text($0.title).tag($0) }
            } label: {
                Text(L("识别引擎", "Engine"))
                Text(settings.engine.detail)
            }
            .pickerStyle(.segmented)

            Picker(L("识别语言", "Dictation language"), selection: $settings.localeIdentifier) {
                ForEach(Languages.curated) { Text($0.name).tag($0.id) }
            }

            HStack {
                Picker(L("录音麦克风", "Microphone"), selection: $settings.inputDeviceUID) {
                    Text(L("跟随系统默认", "System Default")).tag("")
                    ForEach(inputDevices) { device in
                        Text(device.name).tag(device.uid)
                    }
                    if !settings.inputDeviceUID.isEmpty && !inputDevices.contains(where: { $0.uid == settings.inputDeviceUID }) {
                        Text(L("上次选择的设备（已断开）", "Previous device (disconnected)")).tag(settings.inputDeviceUID)
                    }
                }
                Button {
                    inputDevices = AudioInputDevices.available()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(L("刷新麦克风列表", "Refresh microphone list"))
            }
            Text(L("建议固定为内置或 USB 麦克风，可避免蓝牙耳机切换通话模式带来的开头延迟。",
                   "Pinning the built-in or USB mic avoids Bluetooth HFP switching delay."))
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker(L("快捷键", "Hotkey"), selection: $settings.hotkey) {
                ForEach(HotkeyChoice.allCases) { Text($0.title).tag($0) }
            }
            if settings.hotkey == .fn {
                Text(L("使用 Fn 键时，请在「系统设置 → 键盘」里把「按下 🌐 键时」设为「不执行任何操作」。",
                       "With the Fn key, set \"Press 🌐 key to\" to \"Do Nothing\" in System Settings → Keyboard."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            LabeledContent(L("状态", "Status")) {
                HStack(spacing: 8) {
                    Text(model.modelStatusText)
                        .foregroundStyle(model.modelState == .needsAPIKey || model.modelState == .needsDownload ? .orange : .secondary)
                    if model.modelState == .needsAPIKey {
                        Button(L("去填写密钥", "Add Key")) {
                            model.settingsTab = .api
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }

        if settings.engine == .qwenCloud {
            Section {
                QwenASRModelPicker(selection: $settings.qwenASRModel, checker: cloudModelChecker)
                Toggle(isOn: $settings.cloudStreaming) {
                    Text(L("边说边显示（实时流式）", "Live preview while speaking (streaming)"))
                    Text(L("说话时浮窗实时显示识别文字，流式不可用时自动回退到标准识别",
                           "Shows live text in the floating pill as you speak, falling back automatically to standard recognition if unavailable"))
                }
                Toggle(isOn: $cloudModelChecker.autoCheck) {
                    Text(L("自动检查新语音模型", "Check for newer speech models automatically"))
                    Text(L("每天检查阿里云百炼是否有更新模型，并用测试音频实测可用后提醒切换",
                           "Checks Alibaba DashScope daily for newer models and verifies with a test clip before suggesting a switch"))
                }
                HStack(spacing: 10) {
                    Text(cloudModelChecker.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if cloudModelChecker.isBusy {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(L("立即检查", "Check Now")) {
                            Task { await cloudModelChecker.checkNow(automatic: false) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                if case .available(let candidate) = cloudModelChecker.state {
                    HStack {
                        Text(L("实测可用的更新模型：\(candidate.modelID)", "Verified newer model: \(candidate.modelID)"))
                            .font(.callout)
                        Spacer()
                        Button(L("切换到 \(candidate.modelID)", "Switch to \(candidate.modelID)")) {
                            cloudModelChecker.apply(candidate)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            } header: {
                Text(L("千问云端", "Qwen Cloud"))
            } footer: {
                Text(L("音频经加密连接发送至阿里云百炼识别，词汇表自动作为上下文提示。",
                       "Audio is sent over HTTPS to Alibaba DashScope; your vocabulary is passed as context."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Section {
                ForEach(WhisperModel.allCases) { whisperModel in
                    ModelRow(
                        model: whisperModel,
                        store: modelStore,
                        selected: settings.whisperModel == whisperModel
                    ) {
                        settings.whisperModel = whisperModel
                    }
                }
            } header: {
                Text(L("Whisper 本地模型", "Whisper local models"))
            } footer: {
                Text(L("模型从 Hugging Face 下载并校验，保存在「~/Library/Application Support/VoiceInput/Models」，识别全程离线。",
                       "Models are downloaded from Hugging Face, verified, and kept in ~/Library/Application Support/VoiceInput/Models. Recognition stays offline."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let runtime = engineUpdater.runtime, engineUpdater.projectURL != nil {
                Section(L("引擎更新", "Engine updates")) {
                    Toggle(isOn: $engineUpdater.autoCheck) {
                        Text(L("自动检查更快的引擎", "Check for faster engines automatically"))
                        Text(L("每天检查一次 \(runtime.name) 新版本，后台编译测速，明显更快时才提醒更新",
                               "Checks daily for a faster \(runtime.name) release and notifies only when clearly faster"))
                    }
                    LabeledContent(L("当前引擎", "Current engine"), value: "\(runtime.name) \(engineUpdater.currentVersion)")
                    LabeledContent(L("状态", "Status")) {
                        Text(engineUpdater.statusText)
                            .multilineTextAlignment(.trailing)
                    }
                    HStack {
                        Button(L("立即检查", "Check Now")) { Task { await engineUpdater.checkNow() } }
                            .disabled(engineUpdater.isBusy)
                        if engineUpdater.isBusy {
                            ProgressView().controlSize(.small)
                        }
                        Spacer()
                        if case .ready(let candidate) = engineUpdater.state {
                            Button(L("更新并重启（快 \(candidate.percentFaster)%）", "Update and Restart (\(candidate.percentFaster)% faster)")) {
                                engineUpdater.applyUpdate()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 2: Text & AI

    @ViewBuilder
    private var textAITab: some View {
        let ai = Polisher.status(for: settings.localeIdentifier)
        let _ = settings.apiKeyRevision

        Section(L("基础整理", "Clean-up")) {
            Toggle(isOn: $settings.removeFillers) {
                Text(L("去除口头禅", "Remove filler words"))
                Text(L("自动删掉“嗯”“呃”“um”“uh”等语气词", "Drops 嗯, 呃, um, uh and the like"))
            }
            Toggle(isOn: $settings.aiPolish) {
                Text(L("AI 润色", "AI polish"))
                Text(ai.available
                     ? L("用本机 Apple Intelligence 把口语整理成书面语，不联网", "Turns speech into written style with on-device Apple Intelligence, offline")
                     : L("不可用：\(ai.note)", "Unavailable: \(ai.note)"))
            }
            .disabled(!ai.available)
        }

        Section {
            Toggle(isOn: $settings.aiProofread) {
                Text(L("AI 校对中文", "AI proofreading (Chinese)"))
                Text(L("补全标点与断句、修正同音错别字，不改写原话", "Fixes punctuation, breaks, and obvious homophone slips without rewording"))
            }
            Toggle(isOn: $settings.translateToEnglish) {
                Text(L("说中文，输出英文", "Speak Chinese, type English"))
                Text(L("识别出的中文由 AI 翻译成地道英文后再输入", "Translates Chinese dictation into natural English before typing"))
            }

            if settings.translateToEnglish {
                Picker(L("英文语气", "English tone"), selection: $settings.englishTone) {
                    ForEach(EnglishTone.allCases) { Text($0.title).tag($0) }
                }
            }

            if settings.aiProofread || settings.translateToEnglish {
                Picker(L("AI 服务", "AI service"), selection: $settings.aiProvider) {
                    ForEach(AIProvider.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)

                switch settings.aiProvider {
                case .qwen:
                    QwenModelPicker(selection: $settings.qwenTextModel, checker: cloudModelChecker)
                case .openAI:
                    OpenAIModelPicker(selection: $settings.openAIModel)
                case .deepSeek:
                    DeepSeekModelPicker(selection: $settings.deepSeekModel)
                }

                if !AI.hasKey(for: settings.aiProvider) {
                    HStack {
                        Label(
                            L("尚未填写 \(settings.aiProvider.name) API 密钥", "No \(settings.aiProvider.name) API key yet"),
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.callout)
                        .foregroundStyle(.orange)
                        Spacer()
                        Button(L("去「API 服务」填写", "Add in API Keys")) {
                            model.settingsTab = .api
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                Toggle(isOn: $settings.aiFallback) {
                    Text(L("失败时自动改用其他已配置服务", "Fall back to another configured service on failure"))
                    Text(L("比如余额不足、密钥失效、连不上或超时", "On balance exhaustion, invalid key, network errors, or timeouts"))
                }
            }
        } header: {
            Text(L("AI 校对与英文输出", "AI proofreading and English output"))
        } footer: {
            Text(L("仅发送识别后的文字；翻译失败时中文原文会复制到剪贴板。两个开关也可在菜单栏随时切换。",
                   "Sends recognized text only; if translation fails, the Chinese text is copied to the clipboard. Both toggles are also in the menu bar."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Tab 3: API Keys

    @ViewBuilder
    private var apiTab: some View {
        Section {
            AIKeyRow(provider: .qwen, settings: settings, testMode: .asr)
            Picker(L("服务地域", "Region"), selection: $settings.dashScopeRegion) {
                ForEach(DashScopeRegion.allCases) { Text($0.title).tag($0) }
            }
            if settings.dashScopeRegion == .custom {
                TextField(L("自定义 Base URL", "Custom Base URL"), text: $settings.dashScopeCustomBaseURL,
                          prompt: Text("https://.../compatible-mode/v1"))
            }
        } header: {
            Text(L("千问（阿里云百炼）", "Qwen (Alibaba DashScope)"))
        } footer: {
            Text(L("同一个百炼密钥同时用于「千问云端」语音识别和「文字与 AI」里的千问校对/翻译。",
                   "One DashScope key powers both Qwen Cloud speech recognition and Qwen text proofreading/translation."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section {
            AIKeyRow(provider: .deepSeek, settings: settings, testMode: .translate)
            AIKeyRow(provider: .openAI, settings: settings, testMode: .translate)
        } header: {
            Text(L("其他 AI 服务（仅用于文字校对与翻译）", "Other AI services (text only)"))
        } footer: {
            Text(L("OpenAI 需使用 platform.openai.com 的 API 密钥（按用量付费），ChatGPT 登录账号无法直接使用。",
                   "OpenAI requires a pay-as-you-go API key from platform.openai.com; a ChatGPT sign-in won't work here."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Tab 4: General

    @ViewBuilder
    private var generalTab: some View {
        Section(L("外观与习惯", "Appearance & behavior")) {
            Picker(L("界面语言", "Interface language"), selection: $settings.interfaceLanguage) {
                ForEach(InterfaceLanguage.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            Picker(L("外观", "Appearance"), selection: $settings.appearance) {
                ForEach(AppearanceChoice.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            Stepper(value: $settings.typingSpeed, in: 20...150, step: 5) {
                Text(L("你的打字速度：每分钟 \(Int(settings.typingSpeed)) 字", "Your typing speed: \(Int(settings.typingSpeed)) per minute"))
                Text(L("用于估算首页「节省时间」（普通人拼音打字约 40–60 字/分），修改后会重算历史记录",
                       "Used for Time saved on Home (typical speed 40–60/min); changing it recalculates history"))
            }

            Toggle(isOn: $settings.showDockIcon) {
                Text(L("在 Dock 中显示图标", "Show in Dock"))
                Text(L("关闭后，关掉窗口时只保留菜单栏图标", "When off, only the menu bar icon stays after you close the window"))
            }

            Toggle(isOn: launchAtLoginBinding) {
                Text(L("开机自动启动", "Open at login"))
                if let launchNote { Text(launchNote) }
            }
        }

        Section(L("权限", "Permissions")) {
            PermissionRow(
                title: L("麦克风", "Microphone"),
                detail: L("用来听你说话", "To hear you"),
                granted: model.microphoneGranted,
                action: Permissions.requestMicrophoneOrOpenSettings
            )
            PermissionRow(
                title: L("辅助功能", "Accessibility"),
                detail: L("用来监听快捷键、自动输入文字", "To watch for the hotkey and type text"),
                granted: model.accessibilityGranted,
                action: Permissions.requestAccessibility,
                help: Permissions.accessibilityHelp,
                reveal: Permissions.revealAppInFinder
            )
        }

        Section(L("存储与隐私", "Storage & privacy")) {
            Text(settings.engine.isOnline
                 ? L("当前使用千问云端识别，录音通过 HTTPS 发往百炼 API；切换回 Whisper 可恢复完全离线识别。历史记录始终只保存在本机。",
                     "With Qwen Cloud selected, audio is sent over HTTPS to DashScope; switch to Whisper for fully offline recognition. History always stays local.")
                 : L("当前使用 Whisper 离线识别，语音识别全程在本机完成，音频不会上传。历史记录只保存在本机。",
                     "With Whisper selected, speech recognition stays on this Mac and audio is never uploaded. History stays on this Mac."))
                .foregroundStyle(.secondary)

            let _ = modelStore.revision
            let usage = modelStore.localModelsDiskUsage
            LabeledContent(L("已下载的本地模型", "Downloaded local models")) {
                HStack(spacing: 10) {
                    Text(usage > 0 ? modelStore.localModelsSizeText : L("无（0 B）", "None (0 B)"))
                        .foregroundStyle(.secondary)
                    Button(L("一键清理…", "Clear…"), role: .destructive) {
                        confirmingClearModels = true
                    }
                    .disabled(usage == 0)
                }
            }

            Button(L("清空历史记录…", "Clear History…"), role: .destructive) { confirmingClear = true }
                .disabled(settings.history.isEmpty)

            LabeledContent(
                L("版本", "Version"),
                value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("开发版", "Development build")
            )
        }
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding {
            launchAtLogin
        } set: { enabled in
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                launchNote = SMAppService.mainApp.status == .requiresApproval
                    ? L("需要在「系统设置 → 通用 → 登录项」里允许", "Allow it in System Settings → General → Login Items")
                    : nil
            } catch {
                launchNote = L("设置失败：\(error.localizedDescription)", "Couldn't change it: \(error.localizedDescription)")
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
