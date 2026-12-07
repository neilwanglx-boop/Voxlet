import AppKit
import os
import ServiceManagement
import SwiftUI

/// Developer commands for checking the pipeline without the microphone or hotkey.
@MainActor
enum CommandLineTool {
    static let usage = """
    用法:
      Voxlet --transcribe <音频文件> [--engine qwen-cloud|whisper [--model turbo|turboHigh|small] [--stream] [--realtime [--proofread]]] [--locale zh-CN] [--vocab "swt → Swift|macOS"] [--clean] [--polish]
      Voxlet --download-model turbo|turboHigh|small
      Voxlet --clean <文字> [--vocab "V09|swt → Swift"]
      Voxlet --polish <文字>
      Voxlet --translate <中文> [--tone auto|workplace|formal] [--app Outlook]
      Voxlet --proofread <中文> [--provider qwen|deepseek|openai]
      Voxlet --ai-services
      Voxlet --qwen-models
      Voxlet --qwen-model-selftest
      Voxlet --openai-models
      Voxlet --punctuate <文字>
      Voxlet --proofread-guard <校对结果> <原文>
      Voxlet --locales
      Voxlet --ai-status [--locale zh-CN]
      Voxlet --benchmark [音频文件]
      Voxlet --engine-update-test [版本号]
      Voxlet --preview-overlay <输出.png>
      Voxlet --snapshot-window <输出文件夹> [--settings-tab speech|textAI|api|general]
      Voxlet --learn-test <粘贴的原文> <改后的文字> [--translated]
      Voxlet --learn-fix <选中的词> <上一次听写>
      Voxlet --field-probe [--enable]
      Voxlet --watch-selftest
    """

    static func run(_ arguments: [String]) async -> Int32 {
        let localeIdentifier = value(after: "--locale", in: arguments) ?? "zh-CN"
        switch arguments.first {
        case "--transcribe":
            guard arguments.count >= 2 else { break }
            do {
                // Lines are separated by "|", e.g. --vocab "swt, 思维复 → Swift|macOS"
                let vocabulary = Vocabulary(lines: value(after: "--vocab", in: arguments)?
                    .split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) } ?? [])
                let file = URL(fileURLWithPath: arguments[1])
                let started = Date()
                var text: String
                let engineName = value(after: "--engine", in: arguments) ?? "qwen-cloud"
                let local: LocalSpeechEngine
                if engineName == "whisper" {
                    let whisper = WhisperEngine()
                    whisper.localeIdentifier = localeIdentifier
                    if let beam = value(after: "--beam", in: arguments).flatMap(Int.init) { whisper.beamSize = beam }
                    let model = WhisperModel(rawValue: value(after: "--model", in: arguments) ?? "") ?? .turbo
                    try await whisper.load(model)
                    print("模型就绪：Whisper \(model.title)（\(elapsed(since: started))）")
                    local = whisper
                } else {
                    let cloud = QwenCloudASREngine()
                    cloud.localeIdentifier = localeIdentifier
                    guard cloud.isReady else { throw QwenCloudASRError.missingKey }
                    print("引擎就绪：千问云端 \(DashScopeConfig.asrModel)（\(elapsed(since: started))）")
                    local = cloud
                }
                let afterLoad = ProcessMemory.footprint() ?? 0
                if let cloud = local as? QwenCloudASREngine, arguments.contains("--stream") {
                    cloud.streamingOverride = true
                    if arguments.contains("--proofread") {
                        cloud.chunkProcessor = TextCleaner.proofreadingProcessor(localeIdentifier: localeIdentifier, vocabulary: vocabulary, removeFillers: true)
                    }
                    let speakingStarted = Date()
                    let result = try await cloud.simulateStreaming(fileAt: file, vocabulary: vocabulary.terms) { partial in
                        print("  [流式第 \(elapsed(since: speakingStarted))] 浮窗显示：\(partial)")
                    }
                    text = result.text
                    print(String(format: "松开后等待 %.2fs，识别结果：%@", result.waitAfterRelease, text))
                } else if arguments.contains("--realtime") {
                    // Feed the file at speaking speed, like a live dictation, and time the wait after release.
                    if arguments.contains("--proofread") {
                        local.chunkProcessor = TextCleaner.proofreadingProcessor(localeIdentifier: localeIdentifier, vocabulary: vocabulary, removeFillers: true)
                    }
                    let speakingStarted = Date()
                    let result = try await local.simulateDictation(fileAt: file, vocabulary: vocabulary.terms) { partial in
                        print("  [说话第 \(elapsed(since: speakingStarted))] 浮窗显示：\(partial)")
                    }
                    text = result.text
                    print(String(format: "松开后等待 %.2fs，识别结果：%@", result.waitAfterRelease, text))
                    if arguments.contains("--proofread"), local.lastPieceCount > 1 {
                        // The app's last step for proofread multi-piece dictations: the whole text, punctuation only.
                        let check = Date()
                        if let punctuated = try? await AI.repunctuate(text) {
                            text = punctuated
                            print("整段标点（\(elapsed(since: check))）：\(text)")
                        } else {
                            print("整段标点没用上（\(elapsed(since: check))）")
                        }
                    }
                } else {
                    let transcribeStarted = Date()
                    text = try await local.transcribe(fileAt: file, vocabulary: vocabulary.terms)
                    print("识别结果（\(elapsed(since: transcribeStarted))）：\(text)")
                }
                if arguments.contains("--reload") {
                    let gb = { (bytes: Int64) in String(format: "%.2f GB", Double(bytes) / 1_073_741_824) }
                    let afterDecode = ProcessMemory.footprint() ?? 0
                    let reloadStarted = Date()
                    try await local.reload()
                    print("内存：加载后 \(gb(afterLoad))，识别后 \(gb(afterDecode))，重新加载后 \(gb(ProcessMemory.footprint() ?? 0))（重新加载 \(elapsed(since: reloadStarted))）")
                }
                text = vocabulary.apply(to: TextCleaner.normalize(text, localeIdentifier: localeIdentifier))
                print("格式整理：\(text)")
                if arguments.contains("--clean") {
                    text = TextCleaner.removeFillers(text)
                    print("去口头禅：\(text)")
                }
                if arguments.contains("--polish") {
                    print("AI 润色：\(await Polisher.polish(text))")
                }
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--clean":
            // Same local clean-up as a dictation, with --vocab "V09|swt → Swift" for the word list.
            guard arguments.count >= 2 else { break }
            let vocabulary = Vocabulary(lines: value(after: "--vocab", in: arguments)?
                .split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) } ?? [])
            print(TextCleaner.tidy(arguments[1], localeIdentifier: localeIdentifier, vocabulary: vocabulary, removeFillers: true))
            return 0
        case "--polish":
            let status = Polisher.status(for: localeIdentifier)
            guard status.available else {
                print("AI 润色不可用：\(status.note)")
                return 1
            }
            print(await Polisher.polish(arguments.dropFirst().joined(separator: " ")))
            return 0
        case "--locales":
            for language in Languages.curated {
                print("支持：\(language.id)  \(language.name)")
            }
            return 0
        case "--benchmark":
            // Used by the Whisper engine updater: same clip and model, median of three runs, printed as one JSON line.
            let audio = arguments.count >= 2 && !arguments[1].hasPrefix("--")
                ? URL(fileURLWithPath: arguments[1])
                : Bundle.main.url(forResource: "benchmark", withExtension: "m4a")
            guard let audio else { break }
            do {
                let model = Settings.shared.whisperModel
                guard model.isDownloaded else { throw WhisperError.modelMissing }
                let whisper = WhisperEngine()
                try await whisper.load(model)
                whisper.localeIdentifier = "zh-CN"
                var times: [Double] = []
                var text = ""
                for _ in 0..<3 {
                    let started = Date()
                    text = try await whisper.transcribe(fileAt: audio)
                    times.append(Date().timeIntervalSince(started))
                }
                let json = try JSONSerialization.data(withJSONObject: ["seconds": times.sorted()[1], "text": text])
                print(String(decoding: json, as: UTF8.self))
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--engine-update-test":
            // Runs the updater's whole check → download → build → benchmark pipeline, optionally on a given release.
            let updater = EngineUpdater()
            let started = Date()
            let watcher = updater.$state.receive(on: DispatchQueue.main).sink { _ in
                print("[\(elapsed(since: started))] \(updater.statusText)")
            }
            await updater.checkNow(forcing: arguments.count >= 2 ? arguments[1] : nil)
            withExtendedLifetime(watcher) {}
            if case .ready(let candidate) = updater.state {
                print(String(format: "旧版 %.2fs，新版 %.2fs，候选 app：%@", candidate.oldSeconds, candidate.newSeconds, candidate.appURL.path))
            }
            print("结束：\(updater.statusText)")
            return 0
        case "--proofread":
            guard arguments.count >= 2 else { break }
            let started = Date()
            do {
                let result = try await AI.proofread(arguments[1], only: provider(in: arguments))
                print("校对（\(elapsed(since: started))）：\(result)")
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--translate":
            // Uses the DeepSeek key saved in Settings (read from the keychain; never printed).
            guard arguments.count >= 2 else { break }
            let tone = EnglishTone(rawValue: value(after: "--tone", in: arguments) ?? "") ?? .auto
            let started = Date()
            do {
                let english = try await AI.translate(arguments[1], tone: tone, appName: value(after: "--app", in: arguments), only: provider(in: arguments))
                print("英文（\(elapsed(since: started))）：\(english)")
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--login-item-status":
            let status = SMAppService.mainApp.status
            let names: [SMAppService.Status: String] = [.enabled: "已开启", .notRegistered: "未开启", .requiresApproval: "等待在系统设置中允许", .notFound: "未找到"]
            print("开机自动启动：\(names[status] ?? "未知（\(status.rawValue)）")")
            return 0
        case "--ai-services":
            // Which AI services are set up, never the keys themselves.
            for provider in AIProvider.allCases {
                print("\(provider.name)：\(AI.hasKey(for: provider) ? "已保存密钥" : "没有密钥")，模型 \(provider.model)")
            }
            print("首选：\(AIProvider.primary.name)，失败时改用另一个：\(AIProvider.fallbackEnabled ? "开" : "关")，实际顺序：\(AI.services.map(\.name).joined(separator: " → "))")
            return 0
        case "--qwen-models":
            do {
                let entries = try await DashScopeModelCatalog.fetchAllModels()
                let asr = DashScopeModelCatalog.filterASRModels(entries)
                let text = DashScopeModelCatalog.filterTextModels(entries)
                let current = DashScopeConfig.asrModel
                print("千问语音识别模型（共 \(asr.count) 个，当前 \(current)）：")
                for id in asr {
                    let tag = DashScopeModelCatalog.isNewerASR(id, than: current) ? " [更新]" : ""
                    print("  \(id)\(tag)")
                }
                print("千问文本模型（共 \(text.count) 个）：")
                for id in text.prefix(25) {
                    print("  \(id)")
                }
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--qwen-model-selftest":
            return qwenModelSelfTest()
        case "--openai-models":
            // Model names only; the key is never printed.
            do {
                let models = try await AI.openAIModels()
                print("这个 OpenAI 密钥可用的模型（新的在前，共 \(models.count) 个）：")
                print(models.prefix(40).joined(separator: "\n"))
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--ai-status":
            let status = Polisher.status(for: localeIdentifier)
            print(status.available ? "AI 润色可用" : "AI 润色不可用：\(status.note)")
            return 0
        case "--punctuate":
            guard arguments.count >= 2 else { break }
            let started = Date()
            do {
                let result = try await AI.repunctuate(arguments[1], only: provider(in: arguments))
                print("[\(elapsed(since: started))] \(result)")
                return 0
            } catch {
                print("[\(elapsed(since: started))] 失败：\(error.localizedDescription)")
                return 3
            }
        case "--proofread-guard":
            // Offline: would this proofread result be accepted for this original?
            guard arguments.count >= 3 else { break }
            print(AI.looksProofread(arguments[1], original: arguments[2]) ? "放行" : "拦截")
            return 0
        case "--download-model":
            // Same downloader, mirrors and checksums as the Settings page.
            guard arguments.count >= 2, let model = WhisperModel(rawValue: arguments[1]) else { break }
            do {
                let started = Date()
                let lastStep = OSAllocatedUnfairLock(initialState: -1)
                try await ModelStore.fetch(model) { fraction in
                    let step = Int(fraction * 10)
                    if lastStep.withLock({ last in defer { last = step }; return last != step }) {
                        print("下载 \(step * 10)%")
                    }
                }
                print("\(model.title) 已下载并校验（\(model.sizeText)，\(elapsed(since: started))）：\(model.directory.path)")
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--fetch":
            // Exercises the in-app model downloader and checksum on any URL.
            guard arguments.count >= 3 else { break }
            do {
                let started = Date()
                let file = try await FileDownload(url: URL(string: arguments[1])!) { _ in }.start()
                try await ModelStore.verify(file, sha256: arguments[2])
                print("下载并校验通过（\(elapsed(since: started))）：\(file.path)")
                try? FileManager.default.removeItem(at: file)
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--snapshot-window":
            guard arguments.count >= 2 else { break }
            do {
                try snapshotWindow(to: URL(fileURLWithPath: arguments[1]))
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        case "--learn-test":
            guard arguments.count >= 3 else { break }
            let finding = CorrectionFinder.find(original: arguments[1], corrected: arguments[2], translated: arguments.contains("--translated"))
            if let summary = finding.summary { print("整体：\(summary)") }
            for pair in finding.pairs { print("学：\(pair.display)") }
            for skipped in finding.skipped { print("不学：\(skipped)") }
            return 0
        case "--learn-fix":
            guard arguments.count >= 3 else { break }
            if arguments[2].contains(arguments[1]) {
                print("上一次听写里已有，只加参考词：\(arguments[1])")
            } else if let source = CorrectionFinder.replacedPart(of: arguments[2], by: arguments[1]) {
                print("规则：\(source) → \(arguments[1])")
            } else {
                print("没找到对应的错词，只加参考词：\(arguments[1])")
            }
            return 0
        case "--field-probe":
            await fieldProbe(enable: arguments.contains("--enable"))
            return 0
        case "--watch-selftest":
            return watchSelfTest()
        case "--preview-overlay":
            guard arguments.count >= 2 else { break }
            do {
                try renderOverlayPreview(to: URL(fileURLWithPath: arguments[1]))
                return 0
            } catch {
                print("失败：\(error.localizedDescription)")
                return 1
            }
        default:
            break
        }
        print(usage)
        return 1
    }

    /// Which running apps answer to the Electron accessibility switch, and whether the frontmost app's focused field
    /// can be read. Prints sizes only, never the text.
    private static func fieldProbe(enable: Bool) async {
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            let reader = FieldReader(pid: app.processIdentifier)
            print("\(app.localizedName ?? "?")：\(reader.knowsWebAccess ? "有网页辅助开关（Electron/Chromium）" : "原生或不支持开关")")
        }
        guard let front = NSWorkspace.shared.frontmostApplication else { return }
        let reader = FieldReader(pid: front.processIdentifier)
        print("\n前台：\(front.localizedName ?? "?")")
        if enable, reader.enableWebAccess() {
            print("已临时打开网页辅助开关")
            try? await Task.sleep(for: .milliseconds(600))
        }
        defer { reader.restoreWebAccess() }
        guard let element = reader.focusedElement() else {
            print("没有找到焦点输入框")
            return
        }
        print("焦点：\(reader.role(of: element))\(reader.isSecure(element) ? "（密码框）" : "")")
        guard !reader.isSecure(element), let reading = reader.read(element) else {
            print("读不到文字")
            return
        }
        print("读到 \(reading.text.count) 个字，光标：\(reading.selection.map { "\($0.location)+\($0.length)" } ?? "无")")
    }

    /// Follows a dictation in a text view of its own: paste, edit, send. Checks reading, locating and judging together.
    private static func watchSelfTest() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let window = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let textView = NSTextView(frame: window.contentView!.bounds)
        window.contentView!.addSubview(textView)
        window.orderFrontRegardless()
        window.makeFirstResponder(textView)
        func pump(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        setvbuf(stdout, nil, _IOLBF, 0)

        let cases: [(name: String, before: String, inserted: String, edits: [String], after: String)] = [
            ("改错字后发送", "", "我们下周和姑哥云团队开会，讨论PR一版本的发布。", ["我们下周和谷歌云团队开会，讨论PR1版本的发布。", ""], ""),
            ("前后有别的文字", "前面的话。", "这个思维复的项目明天上线。", ["这个Swift的项目明天上线。"], "后面的话"),
            ("没有改动", "", "明天下午三点开会。", [], ""),
            ("改了内容", "", "明天下午三点开会。", ["明天下午四点开会。"], ""),
        ]
        var failures = 0
        for test in cases {
            textView.string = test.before + test.inserted + test.after
            textView.setSelectedRange(NSRange(location: (test.before + test.inserted).utf16.count, length: 0))
            pump(0.2)
            let reader = FieldReader(pid: getpid())
            // This runs inside a main-queue task, so results come back through a lock, not the main queue.
            guard let element = findTextArea(in: AXUIElementCreateApplication(getpid())) else {
                let windows = FieldReader.elements(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute).count
                print("【\(test.name)】找不到自己的输入框（窗口 \(windows) 个，辅助功能信任：\(AXIsProcessTrusted())）")
                return 1
            }
            let watch = EditWatch(inserted: test.inserted, reader: reader, element: element, followFocus: false)
            let box = ResultBox()
            watch.start(after: 0.1, callbackQueue: .global()) { corrected, failure in box.set((corrected, failure)) }
            pump(0.8)
            for edit in test.edits {
                textView.string = edit.isEmpty ? "" : test.before + edit + test.after
                pump(1.2)
            }
            watch.finish()
            let end = Date().addingTimeInterval(5)
            while box.get() == nil, Date() < end { pump(0.05) }
            let result = box.get()
            print("【\(test.name)】")
            guard let corrected = result?.0 else {
                print("  失败：\(result?.1?.rawValue ?? "?")")
                failures += 1
                continue
            }
            print("  读到的最后版本：\(corrected)")
            let finding = CorrectionFinder.find(original: test.inserted, corrected: corrected, translated: false)
            if let summary = finding.summary { print("  整体：\(summary)") }
            for pair in finding.pairs { print("  学：\(pair.display)") }
            for skipped in finding.skipped { print("  不学：\(skipped)") }
        }
        return failures == 0 ? 0 : 1
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (String?, EditWatch.Failure?)?
        func set(_ newValue: (String?, EditWatch.Failure?)) { lock.lock(); value = newValue; lock.unlock() }
        func get() -> (String?, EditWatch.Failure?)? { lock.lock(); defer { lock.unlock() }; return value }
    }

    nonisolated private static func findTextArea(in element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 12 else { return nil }
        if FieldReader.string(element, kAXRoleAttribute) == kAXTextAreaRole as String { return element }
        for attribute in [kAXWindowsAttribute, kAXChildrenAttribute] {
            for child in FieldReader.elements(element, attribute) {
                if let found = findTextArea(in: child, depth: depth + 1) { return found }
            }
        }
        return nil
    }

    /// Draws every page of the main window into PNGs from inside the app (no screen-recording permission needed).
    private static func snapshotWindow(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let demoMode = CommandLine.arguments.contains("--demo")
        let englishMode = CommandLine.arguments.contains("--english")
        let savedStdLang = UserDefaults.standard.object(forKey: InterfaceLanguage.defaultsKey)
        if englishMode {
            UserDefaults.standard.set(InterfaceLanguage.english.rawValue, forKey: InterfaceLanguage.defaultsKey)
        }
        defer {
            if let savedStdLang {
                UserDefaults.standard.set(savedStdLang, forKey: InterfaceLanguage.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: InterfaceLanguage.defaultsKey)
            }
        }
        let demo = demoMode ? Settings.demo(english: englishMode) : nil
        defer { demo?.cleanup() }
        let activeSettings = demo?.settings ?? Settings.shared

        let model = AppModel()
        if demoMode {
            model.microphoneGranted = true
            model.accessibilityGranted = true
        }
        model.modelState = .ready
        if let tabName = value(after: "--settings-tab", in: CommandLine.arguments),
           let tab = SettingsTab(rawValue: tabName) {
            model.settingsTab = tab
        }
        let savedEngine = activeSettings.engine
        if CommandLine.arguments.contains("--qwen-cloud") { activeSettings.engine = .qwenCloud }
        if CommandLine.arguments.contains("--whisper") { activeSettings.engine = .whisper }
        let savedLanguage = activeSettings.interfaceLanguage
        if englishMode { activeSettings.interfaceLanguage = .english }
        defer { activeSettings.interfaceLanguage = savedLanguage }
        defer { activeSettings.engine = savedEngine }
        for page in SidebarItem.allCases {
            model.page = page
            let hosting = NSHostingController(rootView: SnapshotShellView(model: model, settings: activeSettings, modelStore: ModelStore(), engineUpdater: EngineUpdater(), cloudModelChecker: CloudModelChecker()))
            hosting.sceneBridgingOptions = [.toolbars, .title]
            let window = NSWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.toolbarStyle = .unified
            window.title = "Voxlet"
            // --tall shows long pages (Settings) in full.
            window.setContentSize(NSSize(width: 940, height: CommandLine.arguments.contains("--tall") ? 2_300 : 660))
            window.appearance = NSAppearance(named: CommandLine.arguments.contains("--light") ? .aqua : .darkAqua)
            window.backgroundColor = .windowBackgroundColor
            window.alphaValue = 0
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1.0))

            guard let frameView = window.contentView?.superview,
                  let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { continue }
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            let url = directory.appendingPathComponent("window-\(page.rawValue).png")
            try rep.representation(using: .png, properties: [:])?.write(to: url)
            print("已保存 \(url.path)")
            window.orderOut(nil)
        }
    }

    private struct SnapshotShellView: View {
        @ObservedObject var model: AppModel
        @ObservedObject var settings: Settings
        let modelStore: ModelStore
        let engineUpdater: EngineUpdater
        let cloudModelChecker: CloudModelChecker

        var body: some View {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(SidebarItem.allCases) { item in
                        HStack(spacing: 8) {
                            Image(systemName: item.icon)
                                .foregroundStyle(model.page == item ? Color.accentColor : Color.secondary)
                                .frame(width: 20)
                            Text(item.title)
                                .fontWeight(model.page == item ? .medium : .regular)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(model.page == item ? Color.primary.opacity(0.12) : .clear)
                        )
                    }
                    Spacer()
                    VStack(alignment: .leading, spacing: 6) {
                        StatusBadge(model: model)
                        Text("\(Languages.name(for: settings.localeIdentifier)) · \(settings.engine.title) · \(settings.translateToEnglish ? L("输出英文", "English output") : settings.aiProofread ? L("AI 校对", "AI proofreading") : (settings.engine.isOnline ? L("云端", "Cloud") : L("离线", "Offline")))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }
                .padding(.top, 44)
                .padding(.horizontal, 12)
                .padding(.bottom, 14)
                .frame(width: 200)
                .frame(maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))

                Divider()

                Group {
                    switch model.page ?? .home {
                    case .home: HomeView(model: model, settings: settings, engineUpdater: engineUpdater, cloudModelChecker: cloudModelChecker)
                    case .history: HistoryView(settings: settings)
                    case .vocabulary: VocabularyView(settings: settings)
                    case .settings: SettingsView(model: model, settings: settings, modelStore: modelStore, engineUpdater: engineUpdater, cloudModelChecker: cloudModelChecker)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .id(settings.interfaceLanguage)
        }
    }

    /// Renders each overlay state over a sample backdrop, for checking the design without a microphone.
    private static func renderOverlayPreview(to url: URL) throws {
        let english = CommandLine.arguments.contains("--english")
        let savedLang = UserDefaults.standard.object(forKey: InterfaceLanguage.defaultsKey)
        if english {
            UserDefaults.standard.set(InterfaceLanguage.english.rawValue, forKey: InterfaceLanguage.defaultsKey)
        }
        defer {
            if let savedLang {
                UserDefaults.standard.set(savedLang, forKey: InterfaceLanguage.defaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: InterfaceLanguage.defaultsKey)
            }
        }
        func model(_ configure: (OverlayModel) -> Void) -> OverlayModel {
            let model = OverlayModel()
            model.visible = true
            model.startedAt = Date().addingTimeInterval(-7)
            for step in 0..<OverlayModel.levelCount {
                model.levels[step] = CGFloat(0.25 + 0.7 * abs(sin(Double(step) * 0.9)) * (1 - Double(step) / 20))
            }
            configure(model)
            return model
        }
        let models = english ? [
            model { _ in },
            model { $0.text = "Let's meet at 3 PM to review the new release plan" },
            model { $0.locked = true; $0.text = "Remember to bring your laptop" },
            model { $0.phase = .processing; $0.text = "Let's meet at 3 PM to review the release" },
            model { $0.phase = .message("Copied to clipboard — press ⌘V to paste", icon: "doc.on.clipboard") },
        ] : [
            model { _ in },
            model { $0.text = "今天下午3点我们开个会，讨论一下新版本的发布计划" },
            model { $0.locked = true; $0.text = "记得带上电脑" },
            model { $0.phase = .processing; $0.text = "今天下午3点我们开个会" },
            model { $0.phase = .message("已复制到剪贴板，按 ⌘V 粘贴", icon: "doc.on.clipboard") },
        ]
        let content = VStack(spacing: 0) {
            ForEach(models.indices, id: \.self) { index in
                OverlayView(model: models[index]).frame(width: 640, height: 110)
            }
        }
        .background(
            LinearGradient(colors: [Color(red: 0.85, green: 0.88, blue: 0.95), Color(red: 0.55, green: 0.62, blue: 0.78)], startPoint: .top, endPoint: .bottom)
        )
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let tiff = renderer.nsImage?.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw SpeechEngineError.noAudioFormat
        }
        try png.write(to: url)
        print("已保存 \(url.path)")
    }

    /// --provider qwen|deepseek|openai asks only that AI service.
    private static func provider(in arguments: [String]) -> AIProvider? {
        switch value(after: "--provider", in: arguments) {
        case "qwen": return .qwen
        case "deepseek": return .deepSeek
        case "openai": return .openAI
        default: return nil
        }
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    private static func elapsed(since date: Date) -> String {
        String(format: "%.2fs", Date().timeIntervalSince(date))
    }

    private static func qwenModelSelfTest() -> Int32 {
        var failures: [String] = []
        func expect(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        expect(DashScopeModelCatalog.versionTuple(of: "qwen-audio-3.1-asr-flash") == (3, 1, 0), "versionTuple 3.1")
        expect(DashScopeModelCatalog.versionTuple(of: "qwen-audio-3.2.1-asr-flash") == (3, 2, 1), "versionTuple 3.2.1")
        expect(DashScopeModelCatalog.versionTuple(of: "qwen4-asr-flash") == (4, 0, 0), "versionTuple qwen4")
        expect(DashScopeModelCatalog.versionTuple(of: "qwen3-asr-flash") == (3, 0, 0), "versionTuple qwen3")

        expect(DashScopeModelCatalog.isNewerASR("qwen-audio-3.2-asr-flash", than: "qwen-audio-3.1-asr-flash"), "3.2 > 3.1")
        expect(DashScopeModelCatalog.isNewerASR("qwen4-asr-flash", than: "qwen-audio-3.1-asr-flash"), "qwen4 > 3.1")
        expect(DashScopeModelCatalog.isNewerASR("qwen-audio-3.1-asr-flash", than: "qwen3-asr-flash"), "3.1 > qwen3")
        expect(!DashScopeModelCatalog.isNewerASR("qwen3-asr-flash", than: "qwen-audio-3.1-asr-flash"), "qwen3 not > 3.1")
        expect(!DashScopeModelCatalog.isNewerASR("qwen-audio-3.1-asr-flash", than: "qwen-audio-3.1-asr-flash"), "same not newer")
        expect(!DashScopeModelCatalog.isNewerASR("qwen-audio-3.1-asr-flash-2026-09-01", than: "qwen-audio-3.1-asr-flash"), "dated not > alias")

        let sampleEntries: [DashScopeModelCatalog.ModelEntry] = [
            .init(id: "qwen3-asr-flash", created: 100),
            .init(id: "qwen-audio-3.1-asr-flash", created: 200),
            .init(id: "qwen-audio-3.1-asr-flash-2026-09-01", created: 201),
            .init(id: "qwen-audio-3.2-asr-flash", created: 300),
            .init(id: "qwen-audio-3.2-asr-flash-realtime", created: 300),
            .init(id: "qwen-audio-3.2-asr-flash-filetrans", created: 300),
            .init(id: "qwen-audio-3.2-asr-flash-message", created: 300),
            .init(id: "qwen4-asr-flash", created: 400),
            .init(id: "qwen3.8-flash", created: 250),
            .init(id: "qwen3.9-flash", created: 350),
            .init(id: "qwen-vl-max", created: 350),
            .init(id: "deepseek-chat", created: 350),
        ]

        let asr = DashScopeModelCatalog.filterASRModels(sampleEntries)
        expect(asr == ["qwen4-asr-flash", "qwen-audio-3.2-asr-flash", "qwen-audio-3.1-asr-flash", "qwen3-asr-flash"], "filtered ASR order: \(asr)")

        let text = DashScopeModelCatalog.filterTextModels(sampleEntries)
        expect(text == ["qwen3.8-flash", "qwen3.9-flash"], "filtered text models: \(text)")

        if failures.isEmpty {
            print("千问模型发现自检通过（ASR \(asr.count) 个，文本 \(text.count) 个）")
            return 0
        }
        for failure in failures { print("失败：\(failure)") }
        return 1
    }
}
