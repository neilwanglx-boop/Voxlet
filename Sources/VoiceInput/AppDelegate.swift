import AppKit
import Combine
import ServiceManagement
import UserNotifications

/// Owns the dictation flow (hotkey → record → transcribe → type) plus the menu bar item and main window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum State: Equatable {
        case idle
        case recording(locked: Bool)
        case processing
    }

    private let settings = Settings.shared
    private let model = AppModel()
    private let qwenCloudEngine = QwenCloudASREngine()
    private let whisperEngine = WhisperEngine()
    private let modelStore = ModelStore()
    private let engineUpdater = EngineUpdater()
    private let cloudModelChecker = CloudModelChecker()
    private let hotkey = HotkeyMonitor()
    private let overlay = OverlayController()
    private let learner = CorrectionLearner.shared
    private let learnShortcut = LearnShortcut()
    private lazy var mainWindow = MainWindowController(model: model, settings: settings, modelStore: modelStore, engineUpdater: engineUpdater, cloudModelChecker: cloudModelChecker)

    private var engine: LocalSpeechEngine {
        settings.engine == .whisper ? whisperEngine : qwenCloudEngine
    }
    private var cloudState: AppModel.ModelState = .needsAPIKey {
        didSet { publishModelState() }
    }
    /// State of the Whisper local engine.
    private var localState: AppModel.ModelState = .needsDownload {
        didSet { publishModelState() }
    }
    private var localLoadTask: Task<Void, Never>?
    /// Keeps macOS from throttling the app (App Nap) while it records and transcribes in the background.
    private var dictationActivity: NSObjectProtocol?
    private var launchedAsLoginItem = false
    /// The current dictation is being tidied and proofread piece by piece while recording.
    private var proofreadingWhileRecording = false
    private var statusItem: NSStatusItem?
    private var subscriptions: Set<AnyCancellable> = []

    private var state: State = .idle {
        didSet {
            updateStatusIcon()
            switch state {
            case .idle:
                model.phase = .idle
                endDictationActivity()
            case .recording: model.phase = .recording
            case .processing: model.phase = .processing
            }
        }
    }
    private var pressStartedAt: Date?
    private var recordingStartedAt: Date?
    private var lastTapEndedAt: Date?
    private var ignoreNextRelease = false
    private var flashTask: Task<Void, Never>?
    private var recordingWatchdog: Task<Void, Never>?
    private var lastFailedRecording: (samples: [Float], duration: TimeInterval, appName: String?, date: Date)?

    /// Shorter presses are treated as taps (two taps = hands-free mode).
    private let tapThreshold: TimeInterval = 0.3
    private let doubleTapWindow: TimeInterval = 0.45
    /// Keep recording briefly after release so the last syllable isn't cut off.
    private let trailingAudio: Duration = .milliseconds(380)
    private let maxRecordingDuration: TimeInterval = 180
    private let escapeKeyCode: UInt16 = 53

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Only a login-item launch carries this marker on its "open application" event; read it while it's current.
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == AEEventID(kAEOpenApplication)
            && event?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(settings.showDockIcon ? .regular : .accessory)
        NSApp.appearance = settings.appearance.appearance
        installMainMenu()
        installStatusItem()

        hotkey.hotkey = settings.hotkey
        hotkey.onPress = { [weak self] in self?.hotkeyPressed() }
        hotkey.onRelease = { [weak self] in self?.hotkeyReleased() }
        hotkey.onOtherKey = { [weak self] keyCode in self?.otherKeyPressed(keyCode) }
        hotkey.onSystemInterrupt = { [weak self] in self?.handleSystemInterrupt() }
        hotkey.start()

        settings.$localeIdentifier.dropFirst().removeDuplicates()
            .sink { [weak self] id in
                guard let self else { return }
                qwenCloudEngine.localeIdentifier = id
                whisperEngine.localeIdentifier = id
            }
            .store(in: &subscriptions)
        // @Published fires before the new value is stored, so react on the next turn of the run loop.
        settings.$engine.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.activateEngine()
                self?.engineUpdater.selectedEngineChanged()
            }
            .store(in: &subscriptions)
        settings.$whisperModel.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.activateEngine() }
            .store(in: &subscriptions)
        settings.$apiKeyRevision.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.activateEngine() }
            .store(in: &subscriptions)
        settings.$qwenASRModel.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.cloudModelChecker.selectedModelChanged() }
            .store(in: &subscriptions)
        modelStore.onModelsChanged = { [weak self] in self?.activateEngine() }
        qwenCloudEngine.localeIdentifier = settings.localeIdentifier
        whisperEngine.localeIdentifier = settings.localeIdentifier
        Task.detached(priority: .utility) { ModelStore.removeObsoleteModels() }
        settings.$hotkey.dropFirst()
            .sink { [weak self] choice in self?.hotkey.hotkey = choice }
            .store(in: &subscriptions)
        settings.$appearance.dropFirst()
            .sink { choice in NSApp.appearance = choice.appearance }
            .store(in: &subscriptions)
        // Menus are built from L(...) strings, so rebuild the main menu in the new language (the status menu is built on open).
        settings.$interfaceLanguage.dropFirst().removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.installMainMenu() }
            .store(in: &subscriptions)
        settings.$showDockIcon.dropFirst()
            .sink { [weak self] show in self?.applyDockIconPreference(show) }
            .store(in: &subscriptions)

        Permissions.requestMicrophone { [weak self] in self?.model.refreshPermissions() }
        if !Permissions.accessibilityGranted {
            restartHotkeyWhenTrusted()
        }
        activateEngine()
        UNUserNotificationCenter.current().delegate = self
        engineUpdater.onCandidateReady = { [weak self] candidate in self?.notifyEngineUpdate(candidate) }
        engineUpdater.startSchedule()
        cloudModelChecker.onCandidateReady = { [weak self] candidate in self?.notifyCloudModelUpdate(candidate) }
        cloudModelChecker.startSchedule()
        learner.settings = settings
        learnShortcut.onPress = { [weak self] in self?.learnFromSelection() }
        learnShortcut.register()

        // Behave like a normal app when opened by the user; stay quiet when started at login.
        if !launchedAsLoginItem || !Permissions.accessibilityGranted {
            mainWindow.show()
        }
        settings.hasLaunchedBefore = true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show()
        return true
    }

    private func applyDockIconPreference(_ show: Bool) {
        let windowVisible = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        NSApp.setActivationPolicy(show || windowVisible ? .regular : .accessory)
    }

    // MARK: - Hotkey

    private func hotkeyPressed() {
        Diagnostics.note("hotkey down (state: \(state))")
        switch state {
        case .idle:
            pressStartedAt = Date()
            beginRecording()
        case .recording(locked: true):
            ignoreNextRelease = true
            finishRecording()
        default:
            break
        }
    }

    private func hotkeyReleased() {
        if ignoreNextRelease {
            ignoreNextRelease = false
            return
        }
        guard state == .recording(locked: false), let pressStartedAt else { return }
        if Date().timeIntervalSince(pressStartedAt) < tapThreshold {
            if let lastTapEndedAt, Date().timeIntervalSince(lastTapEndedAt) < doubleTapWindow {
                self.lastTapEndedAt = nil
                state = .recording(locked: true)
                overlay.model.locked = true
                overlay.show()
            } else {
                lastTapEndedAt = Date()
                cancelRecording()
            }
            return
        }
        finishRecording()
    }

    private func otherKeyPressed(_ keyCode: UInt16) {
        switch state {
        case .recording(locked: false):
            // The hotkey is being used as part of a shortcut, not for dictation.
            cancelRecording()
        case .recording(locked: true) where keyCode == escapeKeyCode:
            cancelRecording()
            flash(L("已取消", "Cancelled"), icon: "xmark.circle")
        default:
            break
        }
    }

    // MARK: - Dictation

    private func beginRecording() {
        let pressed = Date()
        guard engine.isReady else {
            Diagnostics.note("key press: engine not ready (\(model.modelStatusText))")
            flash(model.modelStatusText, icon: "hourglass")
            return
        }
        guard Permissions.microphoneGranted else {
            Diagnostics.note("key press: no microphone permission")
            flash(L("请先允许麦克风权限", "Allow microphone access first"), icon: "mic.slash")
            Permissions.requestMicrophoneOrOpenSettings()
            return
        }
        flashTask?.cancel()
        overlay.model.reset()
        let overlayModel = overlay.model
        // Start listening before anything else: the setup below can wait, the speaker's first word can't. (Reading an
        // API key, for one, can wait on a keychain prompt after an update.)
        do {
            try engine.start(
                vocabulary: Vocabulary.terms(in: settings.vocabulary),
                onPartial: { text in overlayModel.text = text },
                onLevel: { level in Task { @MainActor in overlayModel.push(level: level) } }
            )
        } catch {
            Diagnostics.note("key press: microphone failed to start: \(error.localizedDescription)")
            flash(error.localizedDescription, icon: "exclamationmark.triangle")
            return
        }
        Diagnostics.note(String(format: "key press: recording started in %.0f ms", Date().timeIntervalSince(pressed) * 1000))
        engine.onStatus = { status in overlayModel.text = status }
        learner.dictationStarted(in: NSWorkspace.shared.frontmostApplication)
        let isLiveStreaming = settings.engine == .qwenCloud && settings.cloudStreaming && DashScopeConfig.region != .custom
        overlay.model.placeholder = settings.translateToEnglish
            ? L("请说中文…（输出英文）", "Speak Chinese… (typed in English)")
            : (isLiveStreaming ? L("请说话…", "Speak now…") : L("请说话…（松开后出字）", "Speak now… (text appears on release)"))
        let vocabulary = Vocabulary(lines: settings.vocabulary)
        // Proofreading runs piece by piece while you talk, so a long dictation isn't proofread all at once after release.
        proofreadingWhileRecording = settings.aiProofread && !settings.translateToEnglish && AI.hasKey
        engine.chunkProcessor = proofreadingWhileRecording
            ? TextCleaner.proofreadingProcessor(localeIdentifier: settings.localeIdentifier, vocabulary: vocabulary, removeFillers: settings.removeFillers)
            : nil
        if settings.engine == .qwenCloud {
            QwenCloudASREngine.warm()
        }
        if (settings.translateToEnglish || settings.aiProofread) && AI.hasKey {
            AI.warm()
        }
        recordingStartedAt = pressed
        dictationActivity = dictationActivity ?? ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Dictation")
        state = .recording(locked: false)
        startRecordingWatchdog()
        // Delay the pill slightly so accidental taps don't flash it.
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            if case .recording = state { overlay.show() }
        }
    }

    private func startRecordingWatchdog() {
        recordingWatchdog?.cancel()
        recordingWatchdog = Task { [weak self] in
            var unpressedPolls = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, case .recording(let locked) = self.state,
                      let started = self.recordingStartedAt else { return }
                let elapsed = Date().timeIntervalSince(started)
                if !locked, elapsed > 0.6 {
                    if self.hotkey.isPhysicallyPressed {
                        unpressedPolls = 0
                    } else {
                        unpressedPolls += 1
                        if unpressedPolls >= 2 {
                            self.hotkey.reset()
                            self.finishRecording()
                            return
                        }
                    }
                } else {
                    unpressedPolls = 0
                }
                if elapsed >= self.maxRecordingDuration {
                    self.hotkey.reset()
                    self.flash(L("已达 3 分钟录音上限，正在识别…", "Reached 3-minute limit; transcribing…"), icon: "clock")
                    self.finishRecording()
                    return
                }
            }
        }
    }

    private func handleSystemInterrupt() {
        if case .recording = state {
            cancelRecording()
        }
    }

    private func finishRecording() {
        recordingWatchdog?.cancel()
        recordingWatchdog = nil
        let duration = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
        state = .processing
        overlay.model.phase = .processing
        overlay.show()
        let localeIdentifier = settings.localeIdentifier
        let removeFillers = settings.removeFillers
        let polish = settings.aiPolish && Polisher.status(for: localeIdentifier).available
        let translate = settings.translateToEnglish
        let tone = settings.englishTone
        let alreadyProofread = proofreadingWhileRecording
        let proofread = settings.aiProofread && AI.hasKey && !alreadyProofread
        let vocabulary = Vocabulary(lines: settings.vocabulary)
        let appName = NSWorkspace.shared.frontmostApplication?.localizedName

        Task {
            defer {
                engine.onStatus = nil
                state = .idle
                learner.dictationEnded()
            }
            do {
                try await Task.sleep(for: trailingAudio)
                let raw = try await engine.finish()
                try await deliverTranscript(
                    raw,
                    duration: duration,
                    appName: appName,
                    localeIdentifier: localeIdentifier,
                    removeFillers: removeFillers,
                    polish: polish,
                    translate: translate,
                    tone: tone,
                    alreadyProofread: alreadyProofread,
                    proofread: proofread,
                    vocabulary: vocabulary,
                    pieceCount: engine.lastPieceCount
                )
                lastFailedRecording = nil
            } catch {
                if !engine.lastRecordedSamples.isEmpty {
                    lastFailedRecording = (engine.lastRecordedSamples, duration, appName, Date())
                }
                engine.cancel()
                flash(L("识别失败：\(error.localizedDescription)", "Recognition failed: \(error.localizedDescription)"), icon: "exclamationmark.triangle")
            }
        }
    }

    private func deliverTranscript(
        _ rawText: String,
        duration: TimeInterval,
        appName: String?,
        localeIdentifier: String,
        removeFillers: Bool,
        polish: Bool,
        translate: Bool,
        tone: EnglishTone,
        alreadyProofread: Bool,
        proofread: Bool,
        vocabulary: Vocabulary,
        pieceCount: Int
    ) async throws {
        var text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alreadyProofread {
            text = TextCleaner.tidy(text, localeIdentifier: localeIdentifier, vocabulary: vocabulary, removeFillers: removeFillers)
        } else if pieceCount > 1 {
            // Pieces were proofread one at a time; one look at the whole text fixes commas and full stops at the joins.
            text = (try? await AI.repunctuate(text)) ?? text
        }
        guard !text.isEmpty else {
            flash(L("没有听清，再说一次吧", "Didn't catch that. Try again?"), icon: "ear")
            return
        }
        var original: String?
        if translate {
            overlay.model.text = L("正在翻译成英文…", "Translating to English…")
            do {
                let english = try await AI.translate(text, tone: tone, appName: appName, vocabulary: vocabulary.terms)
                original = text
                text = english
            } catch {
                // Never type Chinese into what is probably an English conversation; hand it over instead.
                settings.record(text, duration: duration, appName: appName)
                Clipboard.copy(text)
                flash(L("翻译失败：\(error.localizedDescription)。中文已复制到剪贴板", "Translation failed: \(error.localizedDescription). The Chinese is on the clipboard"), icon: "exclamationmark.triangle")
                return
            }
        } else if proofread {
            overlay.model.text = L("正在 AI 校对…", "AI proofreading…")
            text = (try? await AI.proofread(text, vocabulary: vocabulary.terms)) ?? text
        } else if polish {
            text = await Polisher.polish(text, vocabulary: vocabulary.terms)
        }
        settings.record(text, duration: duration, appName: appName, original: original)
        overlay.hide()
        if TextInserter.insert(text) {
            learner.textInserted(text, appName: appName, translated: original != nil)
        } else {
            model.refreshPermissions()
            flash(L("未开启辅助功能，已复制到剪贴板，请按 ⌘V", "Accessibility is off; copied to the clipboard, press ⌘V"), icon: "lock.shield")
        }
    }

    private func cancelRecording() {
        recordingWatchdog?.cancel()
        recordingWatchdog = nil
        engine.onStatus = nil
        engine.cancel()
        state = .idle
        overlay.hide()
        learner.dictationEnded()
    }

    /// The one-key fix: the corrected word selected in any app goes into the vocabulary.
    private func learnFromSelection() {
        guard state == .idle else { return }
        Task {
            let (message, icon) = await learner.learnFromSelection()
            if !message.isEmpty { flash(message, icon: icon) }
        }
    }

    private func flash(_ message: String, icon: String = "info.circle") {
        overlay.model.phase = .message(message, icon: icon)
        overlay.show()
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled, state == .idle else { return }
            overlay.hide()
        }
    }

    /// Activates the selected engine and frees Whisper when switched back to Qwen Cloud.
    private func activateEngine() {
        localLoadTask?.cancel()
        switch settings.engine {
        case .qwenCloud:
            whisperEngine.unload()
            cloudState = AI.hasKey(for: .qwen) ? .ready : .needsAPIKey
        case .whisper:
            let chosen = settings.whisperModel
            guard chosen.isDownloaded else {
                whisperEngine.unload()
                localState = .needsDownload
                return
            }
            if whisperEngine.loadedModel == chosen, whisperEngine.isReady {
                localState = .ready
                return
            }
            loadWhisperModel(chosen)
        }
    }

    private func loadWhisperModel(_ chosen: WhisperModel) {
        localState = .preparing
        localLoadTask = Task {
            do {
                try await whisperEngine.load(chosen)
                // Loading can't be interrupted; drop the model if the engine was switched meanwhile.
                guard settings.engine == .whisper else {
                    whisperEngine.unload()
                    return
                }
                guard !Task.isCancelled else { return }
                localState = .ready
            } catch {
                guard !Task.isCancelled else { return }
                localState = .failed(error.localizedDescription)
            }
        }
    }

    private func endDictationActivity() {
        if let dictationActivity { ProcessInfo.processInfo.endActivity(dictationActivity) }
        dictationActivity = nil
    }

    private func isEngineReadyToSelect(for choice: RecognitionEngine) -> Bool {
        switch choice {
        case .qwenCloud: return AI.hasKey(for: .qwen)
        case .whisper: return settings.whisperModel.isDownloaded
        }
    }

    private func publishModelState() {
        model.modelState = settings.engine == .qwenCloud ? cloudState : localState
    }

    private func notifyEngineUpdate(_ candidate: EngineUpdater.Candidate) {
        let body = L("\(candidate.runtime.name) \(candidate.tag) 实测识别快 \(candidate.percentFaster)%，结果一致。点击查看并更新。", "\(candidate.runtime.name) \(candidate.tag) measured \(candidate.percentFaster)% faster with the same results. Click to review and update.")
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = L("发现更快的语音引擎", "A faster speech engine is available")
            content.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "engine-update", content: content, trigger: nil))
        }
    }

    private func notifyCloudModelUpdate(_ candidate: CloudModelChecker.Candidate) {
        let body = String(format: L("阿里云百炼推出了更新的语音模型 %@，已实测可用（耗时 %.1f 秒）。点击前往设置切换。",
                                    "Alibaba DashScope has a newer speech model %@ (verified in %.1f s). Click to switch in Settings."),
                          candidate.modelID, candidate.seconds)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = L("发现新的千问语音模型", "New Qwen speech model available")
            content.body = body
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "cloud-model-update", content: content, trigger: nil))
        }
    }

    private func restartHotkeyWhenTrusted() {
        Task {
            while !Permissions.accessibilityGranted {
                try? await Task.sleep(for: .seconds(2))
            }
            model.refreshPermissions()
            hotkey.start()
        }
    }

    // MARK: - Menus

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("关于 Voxlet", "About Voxlet"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: L("设置…", "Settings…"), action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: L("隐藏 Voxlet", "Hide Voxlet"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: L("退出 Voxlet", "Quit Voxlet"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        mainMenu.addItem(submenuItem(appMenu))

        // Needed for ⌘C / ⌘V in text fields, including the paste that delivers dictation into our own window.
        let editMenu = NSMenu(title: L("编辑", "Edit"))
        editMenu.addItem(withTitle: L("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: L("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: L("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("拷贝", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        mainMenu.addItem(submenuItem(editMenu))

        let windowMenu = NSMenu(title: L("窗口", "Window"))
        windowMenu.addItem(withTitle: L("最小化", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: L("关闭", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        mainMenu.addItem(submenuItem(windowMenu))

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        let symbol: String
        switch state {
        case .idle: symbol = "waveform"
        case .recording: symbol = "waveform.circle.fill"
        case .processing: symbol = "ellipsis.circle"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Voxlet")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(info("Voxlet · \(model.statusText)"))
        menu.addItem(info(L("按住 \(settings.hotkey.title) 说话，松开自动输入", "Hold \(settings.hotkey.title) to speak; release to type")))
        menu.addItem(.separator())
        menu.addItem(action(L("打开主界面…", "Open Voxlet…"), #selector(showMainWindow)))
        if state == .idle, let failed = lastFailedRecording, Date().timeIntervalSince(failed.date) < 600 {
            menu.addItem(action(L("🔄 重试上次失败的识别", "🔄 Retry Last Failed Dictation"), #selector(retryLastFailedRecording)))
        }
        if case .ready(let candidate) = engineUpdater.state {
            menu.addItem(action(L("⚡️ 发现更快的语音引擎（快 \(candidate.percentFaster)%）…", "⚡️ A faster speech engine is available (\(candidate.percentFaster)% faster)…"), #selector(showSettings)))
        }
        if case .available(let candidate) = cloudModelChecker.state {
            menu.addItem(action(L("⚡️ 发现新千问语音模型（\(candidate.modelID)）…", "⚡️ New Qwen speech model (\(candidate.modelID))…"), #selector(showSettings)))
        }
        menu.addItem(.separator())

        let english = action(L("说中文，输出英文", "Speak Chinese, type English"), #selector(toggleEnglishOutput))
        english.state = settings.translateToEnglish ? .on : .off
        english.toolTip = L("识别出的中文由 AI 翻译成地道英文后再输入", "AI turns what you said in Chinese into natural English before typing")
        menu.addItem(english)
        let proofread = action(L("AI 校对中文", "AI proofreading (Chinese)"), #selector(toggleProofread))
        proofread.state = settings.aiProofread ? .on : .off
        proofread.toolTip = L("输出中文时由 AI 补全标点、修正错别字", "AI fixes punctuation and wrong characters in Chinese output")
        menu.addItem(proofread)

        menu.addItem(submenu(L("识别引擎：\(settings.engine.title)", "Engine: \(settings.engine.title)"), RecognitionEngine.allCases.map { choice in
            let item = action(choice.title, #selector(selectEngine(_:)))
            item.representedObject = choice.rawValue
            item.state = choice == settings.engine ? .on : .off
            item.toolTip = choice.detail
            return item
        }))

        menu.addItem(submenu(L("识别语言：\(Languages.name(for: settings.localeIdentifier))", "Language: \(Languages.name(for: settings.localeIdentifier))"), Languages.curated.map { language in
            let item = action(language.name, #selector(selectLanguage(_:)))
            item.representedObject = language.id
            item.state = language.id == settings.localeIdentifier ? .on : .off
            return item
        }))

        var historyItems = settings.history.prefix(10).map { entry -> NSMenuItem in
            let title = entry.text.count > 40 ? String(entry.text.prefix(40)) + "…" : entry.text
            let item = action(title, #selector(copyHistoryItem(_:)))
            item.representedObject = entry.text
            item.toolTip = entry.text
            return item
        }
        if historyItems.isEmpty {
            historyItems = [info(L("暂无记录", "Nothing yet"))]
        }
        menu.addItem(submenu(L("最近记录（点击复制）", "Recent (click to copy)"), historyItems))

        if !Permissions.microphoneGranted || !Permissions.accessibilityGranted {
            menu.addItem(.separator())
            if !Permissions.microphoneGranted {
                menu.addItem(action(L("⚠️ 麦克风未允许 — 点击设置", "⚠️ Microphone not allowed — click to fix"), #selector(openMicrophoneSettings)))
            }
            if !Permissions.accessibilityGranted {
                menu.addItem(action(L("⚠️ 辅助功能未允许 — 点击设置", "⚠️ Accessibility not allowed — click to fix"), #selector(openAccessibilitySettings)))
            }
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("退出 Voxlet", "Quit Voxlet"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func info(_ title: String) -> NSMenuItem {
        NSMenuItem(title: title, action: nil, keyEquivalent: "")
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    private func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let menu = NSMenu()
        items.forEach(menu.addItem)
        let item = submenuItem(menu)
        item.title = title
        return item
    }

    private func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem()
        item.submenu = menu
        return item
    }

    @objc private func retryLastFailedRecording() {
        guard state == .idle, let failed = lastFailedRecording else { return }
        guard engine.isReady else {
            flash(model.modelStatusText, icon: "hourglass")
            return
        }
        state = .processing
        overlay.model.reset()
        overlay.model.phase = .processing
        overlay.model.text = L("正在重新识别…", "Retrying transcription…")
        overlay.show()

        let localeIdentifier = settings.localeIdentifier
        let removeFillers = settings.removeFillers
        let polish = settings.aiPolish && Polisher.status(for: localeIdentifier).available
        let translate = settings.translateToEnglish
        let tone = settings.englishTone
        let vocabulary = Vocabulary(lines: settings.vocabulary)
        let proofread = settings.aiProofread && AI.hasKey
        engine.chunkProcessor = nil

        Task {
            defer { state = .idle }
            do {
                let raw = try await engine.transcribeSavedSamples(failed.samples, vocabulary: vocabulary.terms)
                try await deliverTranscript(
                    raw,
                    duration: failed.duration,
                    appName: failed.appName,
                    localeIdentifier: localeIdentifier,
                    removeFillers: removeFillers,
                    polish: polish,
                    translate: translate,
                    tone: tone,
                    alreadyProofread: false,
                    proofread: proofread,
                    vocabulary: vocabulary,
                    pieceCount: engine.lastPieceCount
                )
                lastFailedRecording = nil
            } catch {
                flash(L("重试失败：\(error.localizedDescription)", "Retry failed: \(error.localizedDescription)"), icon: "exclamationmark.triangle")
            }
        }
    }

    @objc private func showMainWindow() {
        mainWindow.show()
    }

    @objc private func showSettings() {
        mainWindow.show(page: .settings)
    }

    @objc private func toggleProofread() {
        settings.aiProofread.toggle()
        if settings.aiProofread, !AI.hasKey {
            mainWindow.show(page: .settings, settingsTab: .api)
        }
    }

    @objc private func toggleEnglishOutput() {
        settings.translateToEnglish.toggle()
        if settings.translateToEnglish, !AI.hasKey {
            mainWindow.show(page: .settings, settingsTab: .api)
        }
    }

    @objc private func selectEngine(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let choice = RecognitionEngine(rawValue: raw) else { return }
        settings.engine = choice
        if !isEngineReadyToSelect(for: choice) {
            mainWindow.show(page: .settings, settingsTab: choice == .qwenCloud ? .api : .speech)
        }
    }

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        settings.localeIdentifier = id
    }

    @objc private func copyHistoryItem(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        Clipboard.copy(text)
        flash(L("已复制到剪贴板", "Copied to the clipboard"), icon: "doc.on.clipboard")
    }

    @objc private func openMicrophoneSettings() {
        Permissions.requestMicrophoneOrOpenSettings()
    }

    @objc private func openAccessibilitySettings() {
        Permissions.requestAccessibility()
    }
}

extension AppDelegate: UNUserNotificationCenterDelegate {
    /// Clicking the "faster engine" notification opens Settings, where the update button is.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let learned = response.notification.request.identifier.hasPrefix("learned")
        await MainActor.run { mainWindow.show(page: learned ? .vocabulary : .settings) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
