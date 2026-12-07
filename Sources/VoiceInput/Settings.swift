import AppKit

/// The language of Voxlet's own interface (not the dictation language).
enum InterfaceLanguage: String, CaseIterable, Identifiable {
    case chinese = "zh"
    case english = "en"

    static let defaultsKey = "interfaceLanguage"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chinese: return "中文"
        case .english: return "English"
        }
    }

    /// Dates and numbers are written for the interface language, not the system's.
    static var locale: Locale { Locale(identifier: current == .english ? "en_US" : "zh_CN") }

    /// Read straight from the defaults so it works from any thread.
    static var current: InterfaceLanguage {
        InterfaceLanguage(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .chinese
    }
}

/// The Chinese or the English text, whichever the interface is set to.
func L(_ chinese: String, _ english: String) -> String {
    InterfaceLanguage.current == .english ? english : chinese
}

enum HotkeyChoice: String, CaseIterable, Identifiable {
    case rightOption
    case rightCommand
    case fn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightOption: return L("右 Option ⌥", "Right Option ⌥")
        case .rightCommand: return L("右 Command ⌘", "Right Command ⌘")
        case .fn: return "Fn 🌐"
        }
    }

    /// Virtual key code reported in flagsChanged events.
    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .rightCommand: return 54
        case .fn: return 63
        }
    }

    /// Device-dependent modifier bit, so the left-hand key doesn't trigger dictation.
    var modifierMask: UInt {
        switch self {
        case .rightOption: return 0x40   // NX_DEVICERALTKEYMASK
        case .rightCommand: return 0x10  // NX_DEVICERCMDKEYMASK
        case .fn: return NSEvent.ModifierFlags.function.rawValue
        }
    }
}

enum RecognitionEngine: String, CaseIterable, Identifiable {
    case qwenCloud
    case whisper

    var id: String { rawValue }

    var title: String {
        switch self {
        case .qwenCloud: return L("千问云端", "Qwen Cloud")
        case .whisper: return L("Whisper（本地）", "Whisper (Local)")
        }
    }

    var detail: String {
        switch self {
        case .qwenCloud: return L("在线识别（\(DashScopeConfig.defaultASRModel)），不占硬盘和内存，自动追踪新模型",
                                   "Online via Alibaba DashScope (\(DashScopeConfig.defaultASRModel)); zero local storage or RAM, auto-tracks newer models")
        case .whisper: return L("离线识别备选，中英混说与术语准确，需手动下载模型（约 574 MB）",
                                "Offline backup: accurate on mixed Chinese/English terms; manual model download (~574 MB)")
        }
    }

    /// Sends audio to an online API rather than running a model on this Mac.
    var isOnline: Bool { self == .qwenCloud }

    /// Runs a downloaded model on this Mac.
    var usesLocalModel: Bool { self == .whisper }

    /// The bundled runtime that runs this engine's model, which the engine updater keeps current (nil: cloud).
    var runtime: EngineRuntime? {
        self == .whisper ? .whisper : nil
    }

    /// The name the command line's --engine takes.
    var commandLineName: String {
        switch self {
        case .qwenCloud: return "qwen-cloud"
        case .whisper: return "whisper"
        }
    }
}

enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L("跟随系统", "System")
        case .light: return L("浅色", "Light")
        case .dark: return L("深色", "Dark")
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

struct Language: Equatable, Identifiable {
    let id: String
    let chineseName: String
    let englishName: String

    var name: String { L(chineseName, englishName) }
}

enum Languages {
    static let curated: [Language] = [
        Language(id: "zh-CN", chineseName: "中文（普通话）", englishName: "Chinese (Mandarin)"),
        Language(id: "zh-TW", chineseName: "中文（台湾）", englishName: "Chinese (Taiwan)"),
        Language(id: "zh-HK", chineseName: "粤语（香港）", englishName: "Cantonese (Hong Kong)"),
        Language(id: "en-US", chineseName: "英语（美国）", englishName: "English (US)"),
        Language(id: "en-GB", chineseName: "英语（英国）", englishName: "English (UK)"),
        Language(id: "ja-JP", chineseName: "日语", englishName: "Japanese"),
        Language(id: "ko-KR", chineseName: "韩语", englishName: "Korean"),
    ]

    static func name(for id: String) -> String {
        curated.first { $0.id == id }?.name ?? id
    }
}

struct HistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var date: Date
    /// Seconds of speech.
    var duration: TimeInterval
    /// App the text was typed into.
    var appName: String?
    /// What was actually said, when the text was translated before typing.
    var original: String?
}

/// Persisted preferences, history and usage stats. Observable so the window updates live.
@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()

    /// Default typing speed for the time-saved estimate, in characters (or English words) per minute. People commonly type
    /// Chinese with pinyin at 40–60 a minute; a study of 168,000 English typists averaged about 52 words a minute
    /// (Dhakal et al., CHI 2018).
    static let defaultTypingSpeed = 50.0
    /// The speed earlier versions used, for records saved before the setting existed.
    private static let legacyTypingSpeed = 40.0

    private enum Key {
        static let locale = "locale"
        static let hotkey = "hotkey"
        static let removeFillers = "removeFillers"
        static let aiPolish = "aiPolish"
        static let vocabulary = "vocabulary"
        static let history = "historyEntries"
        static let legacyHistory = "history"
        static let totalWords = "totalWords"
        static let totalSessions = "totalSessions"
        static let totalSeconds = "totalSeconds"
        static let savedSeconds = "savedSeconds"
        static let hasLaunchedBefore = "hasLaunchedBefore"
        static let showDockIcon = "showDockIcon"
        static let engine = "engine"
        static let whisperModel = "whisperModel"
        static let translateToEnglish = "translateToEnglish"
        static let englishTone = "englishTone"
        static let aiProofread = "aiProofread"
        static let typingSpeed = "typingSpeed"
        static let savedSecondsSpeed = "savedSecondsSpeed"
        static let appearance = "appearance"
        static let migratedToCloudDefault = "migratedToCloudDefault"
        static let migratedQwenModels2026 = "migratedQwenModels2026"
        static let cloudStreaming = "qwenCloudStreaming"
        static let inputDeviceUID = "inputDeviceUID"
    }

    private let defaults: UserDefaults
    private let historyLimit = 200

    @Published var localeIdentifier: String {
        didSet { defaults.set(localeIdentifier, forKey: Key.locale) }
    }
    @Published var hotkey: HotkeyChoice {
        didSet { defaults.set(hotkey.rawValue, forKey: Key.hotkey) }
    }
    @Published var engine: RecognitionEngine {
        didSet { defaults.set(engine.rawValue, forKey: Key.engine) }
    }
    @Published var whisperModel: WhisperModel {
        didSet { defaults.set(whisperModel.rawValue, forKey: Key.whisperModel) }
    }
    /// Speak Chinese, type English (translated by DeepSeek).
    @Published var translateToEnglish: Bool {
        didSet { defaults.set(translateToEnglish, forKey: Key.translateToEnglish) }
    }
    @Published var englishTone: EnglishTone {
        didSet { defaults.set(englishTone.rawValue, forKey: Key.englishTone) }
    }
    /// Chinese output is proofread by DeepSeek (punctuation, homophones) before typing.
    @Published var aiProofread: Bool {
        didSet { defaults.set(aiProofread, forKey: Key.aiProofread) }
    }
    @Published var removeFillers: Bool {
        didSet { defaults.set(removeFillers, forKey: Key.removeFillers) }
    }
    @Published var aiPolish: Bool {
        didSet { defaults.set(aiPolish, forKey: Key.aiPolish) }
    }
    /// Off = menu bar only once the window is closed.
    @Published var showDockIcon: Bool {
        didSet { defaults.set(showDockIcon, forKey: Key.showDockIcon) }
    }
    /// One entry per line: a term ("Swift") or a fix-up rule ("swt → Swift"). See `Vocabulary`.
    @Published var vocabulary: [String] {
        didSet { defaults.set(vocabulary, forKey: Key.vocabulary) }
    }
    @Published private(set) var history: [HistoryEntry] {
        didSet { saveHistory() }
    }
    @Published private(set) var totalWords: Int {
        didSet { defaults.set(totalWords, forKey: Key.totalWords) }
    }
    @Published private(set) var totalSessions: Int {
        didSet { defaults.set(totalSessions, forKey: Key.totalSessions) }
    }
    @Published private(set) var totalSeconds: Double {
        didSet { defaults.set(totalSeconds, forKey: Key.totalSeconds) }
    }
    @Published private(set) var savedSeconds: Double {
        didSet { defaults.set(savedSeconds, forKey: Key.savedSeconds) }
    }
    /// The user's own typing speed; changing it recomputes the time already saved.
    @Published var typingSpeed: Double {
        didSet {
            defaults.set(typingSpeed, forKey: Key.typingSpeed)
            if typingSpeed != oldValue { recomputeSavedSeconds(from: oldValue) }
        }
    }
    @Published var appearance: AppearanceChoice {
        didSet { defaults.set(appearance.rawValue, forKey: Key.appearance) }
    }
    /// The AI service for proofreading and English output, and whether the other one takes over when it fails.
    @Published var aiProvider: AIProvider {
        didSet { defaults.set(aiProvider.rawValue, forKey: AIProvider.primaryKey) }
    }
    @Published var aiFallback: Bool {
        didSet { defaults.set(aiFallback, forKey: AIProvider.fallbackKey) }
    }
    @Published var openAIModel: String {
        didSet { defaults.set(openAIModel, forKey: AIProvider.openAIModelKey) }
    }
    @Published var deepSeekModel: String {
        didSet { defaults.set(deepSeekModel, forKey: AIProvider.deepSeekModelKey) }
    }
    @Published var dashScopeRegion: DashScopeRegion {
        didSet { defaults.set(dashScopeRegion.rawValue, forKey: DashScopeConfig.regionKey) }
    }
    @Published var dashScopeCustomBaseURL: String {
        didSet { defaults.set(dashScopeCustomBaseURL, forKey: DashScopeConfig.customBaseURLKey) }
    }
    @Published var qwenASRModel: String {
        didSet { defaults.set(qwenASRModel, forKey: DashScopeConfig.asrModelKey) }
    }
    @Published var qwenTextModel: String {
        didSet { defaults.set(qwenTextModel, forKey: DashScopeConfig.textModelKey) }
    }
    @Published var cloudStreaming: Bool {
        didSet { defaults.set(cloudStreaming, forKey: Key.cloudStreaming) }
    }
    @Published var inputDeviceUID: String {
        didSet { defaults.set(inputDeviceUID, forKey: Key.inputDeviceUID) }
    }
    /// Bumped whenever an API key is saved or deleted so Settings and AppDelegate refresh immediately.
    @Published var apiKeyRevision = 0
    @Published var interfaceLanguage: InterfaceLanguage {
        didSet { defaults.set(interfaceLanguage.rawValue, forKey: InterfaceLanguage.defaultsKey) }
    }

    var hasLaunchedBefore: Bool {
        get { defaults.bool(forKey: Key.hasLaunchedBefore) }
        set { defaults.set(newValue, forKey: Key.hasLaunchedBefore) }
    }

    static func demo(english: Bool = false) -> (settings: Settings, cleanup: () -> Void) {
        let suiteName = "local.voiceinput.demo.\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: suiteName)!
        suite.set(english ? InterfaceLanguage.english.rawValue : InterfaceLanguage.chinese.rawValue, forKey: InterfaceLanguage.defaultsKey)
        suite.set(RecognitionEngine.qwenCloud.rawValue, forKey: Key.engine)
        suite.set(english ? "en-US" : "zh-CN", forKey: Key.locale)
        suite.set(HotkeyChoice.rightOption.rawValue, forKey: Key.hotkey)
        suite.set(true, forKey: Key.cloudStreaming)
        suite.set(true, forKey: Key.removeFillers)
        suite.set(12_840, forKey: Key.totalWords)
        suite.set(215, forKey: Key.totalSessions)
        suite.set(4_620.0, forKey: Key.totalSeconds)
        suite.set(10_780.0, forKey: Key.savedSeconds)
        suite.set(Self.defaultTypingSpeed, forKey: Key.typingSpeed)
        suite.set(Self.defaultTypingSpeed, forKey: Key.savedSecondsSpeed)
        suite.set(["Swift", "macOS", "Kubernetes", "PostgreSQL", "V09", "思维复 → Swift"], forKey: Key.vocabulary)
        let now = Date()
        let entries = english ? [
            HistoryEntry(text: "I just built a macOS menu bar app in Swift; let's review the release plan at 3 PM.", date: now.addingTimeInterval(-300), duration: 7.4, appName: "Slack"),
            HistoryEntry(text: "Please check the Kubernetes rollout status before merging PR1.", date: now.addingTimeInterval(-2_400), duration: 6.1, appName: "Xcode"),
        ] : [
            HistoryEntry(text: "今天下午三点我们开个会，讨论新版本的发布计划。", date: now.addingTimeInterval(-300), duration: 7.4, appName: "Slack"),
            HistoryEntry(text: "Please check the Kubernetes rollout status before merging PR1.", date: now.addingTimeInterval(-2_400), duration: 6.1, appName: "Xcode"),
        ]
        if let data = try? JSONEncoder().encode(entries) {
            suite.set(data, forKey: Key.history)
        }
        let demoSettings = Settings(defaults: suite)
        return (demoSettings, { suite.removePersistentDomain(forName: suiteName) })
    }

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.locale: "zh-CN",
            Key.hotkey: HotkeyChoice.rightOption.rawValue,
            Key.removeFillers: true,
            Key.aiPolish: false,
            Key.showDockIcon: true,
            Key.cloudStreaming: true,
        ])
        localeIdentifier = defaults.string(forKey: Key.locale) ?? "zh-CN"
        hotkey = HotkeyChoice(rawValue: defaults.string(forKey: Key.hotkey) ?? "") ?? .rightOption
        // One-time default switch to online Qwen Cloud so local models are opt-in and never downloaded by default.
        if !defaults.bool(forKey: Key.migratedToCloudDefault) {
            defaults.set(true, forKey: Key.migratedToCloudDefault)
            defaults.set(RecognitionEngine.qwenCloud.rawValue, forKey: Key.engine)
        }
        // Upgrade untouched legacy Qwen defaults to the latest 2026 models.
        if !defaults.bool(forKey: Key.migratedQwenModels2026) {
            defaults.set(true, forKey: Key.migratedQwenModels2026)
            let currentASR = defaults.string(forKey: DashScopeConfig.asrModelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if currentASR.isEmpty || currentASR == "qwen3-asr-flash" {
                defaults.set(DashScopeConfig.defaultASRModel, forKey: DashScopeConfig.asrModelKey)
            }
            let currentText = defaults.string(forKey: DashScopeConfig.textModelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if currentText.isEmpty || currentText == "qwen-flash" {
                defaults.set(DashScopeConfig.defaultTextModel, forKey: DashScopeConfig.textModelKey)
            }
        }
        // Unrecognized legacy engine values ("apple", "senseVoice", "qwen3", "funASR") fall back to .qwenCloud.
        engine = RecognitionEngine(rawValue: defaults.string(forKey: Key.engine) ?? "") ?? .qwenCloud
        whisperModel = WhisperModel(rawValue: defaults.string(forKey: Key.whisperModel) ?? "") ?? .turbo
        translateToEnglish = defaults.bool(forKey: Key.translateToEnglish)
        englishTone = EnglishTone(rawValue: defaults.string(forKey: Key.englishTone) ?? "") ?? .auto
        aiProofread = defaults.bool(forKey: Key.aiProofread)
        removeFillers = defaults.bool(forKey: Key.removeFillers)
        aiPolish = defaults.bool(forKey: Key.aiPolish)
        showDockIcon = defaults.bool(forKey: Key.showDockIcon)
        vocabulary = defaults.stringArray(forKey: Key.vocabulary) ?? []
        totalWords = defaults.integer(forKey: Key.totalWords)
        totalSessions = defaults.integer(forKey: Key.totalSessions)
        totalSeconds = defaults.double(forKey: Key.totalSeconds)
        savedSeconds = defaults.double(forKey: Key.savedSeconds)
        typingSpeed = defaults.object(forKey: Key.typingSpeed) as? Double ?? Self.defaultTypingSpeed
        appearance = AppearanceChoice(rawValue: defaults.string(forKey: Key.appearance) ?? "") ?? .system
        interfaceLanguage = InterfaceLanguage.current
        aiProvider = AIProvider.primary
        aiFallback = AIProvider.fallbackEnabled
        // The model actually in use: an empty value left by the old text field means the default.
        openAIModel = AIProvider.openAI.model
        deepSeekModel = AIProvider.deepSeek.model
        dashScopeRegion = DashScopeConfig.region
        dashScopeCustomBaseURL = DashScopeConfig.customBaseURL
        qwenASRModel = DashScopeConfig.asrModel
        qwenTextModel = DashScopeConfig.textModel
        cloudStreaming = defaults.bool(forKey: Key.cloudStreaming)
        inputDeviceUID = defaults.string(forKey: Key.inputDeviceUID) ?? ""
        history = Self.loadHistory(from: defaults)
        // Time saved so far was counted at the old fixed speed; bring it in line with the current one.
        let countedAt = defaults.object(forKey: Key.savedSecondsSpeed) as? Double ?? Self.legacyTypingSpeed
        if countedAt != typingSpeed { recomputeSavedSeconds(from: countedAt) }
    }

    /// Seconds saved by one dictation at `speed`: the time typing it would take, minus the time spent talking.
    private static func saved(words: Int, duration: TimeInterval, speed: Double) -> Double {
        max(0, Double(words) / speed * 60 - duration)
    }

    /// Recounts the time saved at the current typing speed: exactly for dictations still in the history, and by
    /// scaling for older ones, whose word counts and durations weren't kept.
    private func recomputeSavedSeconds(from oldSpeed: Double) {
        var before = 0.0, after = 0.0
        for entry in history {
            let words = TextStats.wordCount(entry.original ?? entry.text)
            before += Self.saved(words: words, duration: entry.duration, speed: oldSpeed)
            after += Self.saved(words: words, duration: entry.duration, speed: typingSpeed)
        }
        let older = max(0, savedSeconds - before)
        savedSeconds = after + older * oldSpeed / typingSpeed
        defaults.set(typingSpeed, forKey: Key.savedSecondsSpeed)
    }

    func record(_ text: String, duration: TimeInterval, appName: String?, original: String? = nil) {
        let words = TextStats.wordCount(original ?? text)
        let entry = HistoryEntry(text: text, date: Date(), duration: duration, appName: appName, original: original)
        history = Array(([entry] + history).prefix(historyLimit))
        totalWords += words
        totalSessions += 1
        totalSeconds += duration
        savedSeconds += Self.saved(words: words, duration: duration, speed: typingSpeed)
    }

    func deleteHistory(id: UUID) {
        history.removeAll { $0.id == id }
    }

    func clearHistory() {
        history = []
    }

    private static func loadHistory(from defaults: UserDefaults) -> [HistoryEntry] {
        if let data = defaults.data(forKey: Key.history),
           let entries = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            return entries
        }
        // The first version stored plain strings.
        let legacy = defaults.stringArray(forKey: Key.legacyHistory) ?? []
        return legacy.map { HistoryEntry(text: $0, date: Date(), duration: 0, appName: nil) }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: Key.history)
        }
        defaults.removeObject(forKey: Key.legacyHistory)
    }
}
