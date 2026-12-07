import AppKit
import Carbon.HIToolbox
import UserNotifications

/// Learns vocabulary from the fixes the user makes to a dictation right after it is pasted, and from the one-key fix
/// (select the corrected word, press ⌃⌥V). Everything stays on this Mac.
@MainActor
final class CorrectionLearner: ObservableObject {
    static let shared = CorrectionLearner()

    enum Mode: String, CaseIterable, Identifiable {
        case off, record, learn
        var id: Mode { self }
        var title: String {
            switch self {
            case .off: return L("关闭", "Off")
            case .record: return L("只记录，不加词", "Record only")
            case .learn: return L("自动加入词汇", "Add to vocabulary")
            }
        }
    }

    struct Candidate: Codable, Identifiable, Equatable {
        var pair: CorrectionFinder.Pair
        var count: Int
        var lastSeen: Date
        var id: String { pair.key }
    }

    struct LogEntry: Codable, Identifiable, Equatable {
        var id = UUID()
        var date: Date
        var app: String
        var message: String
    }

    typealias Pair = CorrectionFinder.Pair

    @Published var mode: Mode {
        didSet {
            defaults.set(mode.rawValue, forKey: Key.mode)
            if mode == .off { stopWatching() }
        }
    }
    /// How many separate dictations must show the same fix before it is added.
    @Published var threshold: Int {
        didSet { defaults.set(threshold, forKey: Key.threshold) }
    }
    @Published private(set) var pending: [Candidate] { didSet { save(pending, Key.pending) } }
    /// Added by learning (automatically or with the shortcut), newest first.
    @Published private(set) var learned: [Pair] { didSet { save(learned, Key.learned) } }
    /// Fixes the user turned down or deleted; never learned again.
    @Published private(set) var rejected: [String] { didSet { defaults.set(rejected, forKey: Key.rejected) } }
    @Published private(set) var log: [LogEntry] { didSet { save(log, Key.log) } }

    weak var settings: Settings?

    private let defaults = UserDefaults.standard
    private var reader: FieldReader?
    private var watch: EditWatch?
    private var dictating = false
    private(set) var lastInserted: (text: String, translated: Bool)?

    private enum Key {
        static let mode = "learnMode"
        static let threshold = "learnThreshold"
        static let pending = "learnPending"
        static let learned = "learnLearned"
        static let rejected = "learnRejected"
        static let log = "learnLog"
    }

    private init() {
        mode = Mode(rawValue: defaults.string(forKey: Key.mode) ?? "") ?? .learn
        let savedThreshold = defaults.integer(forKey: Key.threshold)
        threshold = (1...3).contains(savedThreshold) ? savedThreshold : 2
        pending = Self.load(Key.pending) ?? []
        learned = Self.load(Key.learned) ?? []
        rejected = defaults.stringArray(forKey: Key.rejected) ?? []
        log = Self.load(Key.log) ?? []
    }

    // MARK: Following dictations

    /// Called once the microphone runs. Ends the previous watch with what it saw, and asks the app being dictated
    /// into to describe its text (Electron apps), in time for the paste.
    func dictationStarted(in app: NSRunningApplication?) {
        dictating = true
        watch?.finish()
        watch = nil
        guard mode != .off, let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            releaseReader()
            return
        }
        if reader?.pid != app.processIdentifier {
            releaseReader()
            reader = FieldReader(pid: app.processIdentifier)
        }
        let reader = reader
        DispatchQueue.global(qos: .userInitiated).async { reader?.enableWebAccess() }
    }

    /// The dictation was pasted; follow it in its field.
    func textInserted(_ text: String, appName: String?, translated: Bool) {
        dictating = false
        lastInserted = (text, translated)
        guard mode != .off, let reader else { return }
        let app = appName ?? "?"
        let watch = EditWatch(inserted: text, reader: reader)
        self.watch = watch
        watch.start { [weak self] corrected, failure in
            self?.watchEnded(watch, app: app, translated: translated, corrected: corrected, failure: failure)
        }
    }

    /// The dictation was cancelled or failed before anything was pasted.
    func dictationEnded() {
        dictating = false
        if watch == nil { releaseReader() }
    }

    private func stopWatching() {
        watch?.finish()
        watch = nil
        releaseReader()
    }

    private func releaseReader() {
        guard let reader else { return }
        self.reader = nil
        DispatchQueue.global(qos: .utility).async { reader.restoreWebAccess() }
    }

    private func watchEnded(_ ended: EditWatch, app: String, translated: Bool, corrected: String?, failure: EditWatch.Failure?) {
        if watch === ended {
            watch = nil
            if !dictating { releaseReader() }
        }
        if let failure {
            let reason: String
            switch failure {
            case .noField: reason = L("没找到光标所在的输入框", "couldn't find the text field")
            case .secure: reason = L("密码框，不读", "password field, not read")
            case .unreadable: reason = L("这个软件不提供输入框里的文字", "this app doesn't share the field's text")
            case .notFound: reason = L("输入框里没找到刚粘贴的文字", "the pasted text wasn't found in the field")
            }
            note(app, L("读不到：", "Can't read: ") + reason)
            return
        }
        guard let corrected else { return }
        let original = ended.inserted.trimmingCharacters(in: .whitespacesAndNewlines)
        let edited = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard original != edited else {
            note(app, L("能读到，没有改动", "Readable, no changes"))
            return
        }
        let finding = CorrectionFinder.find(original: original, corrected: edited, translated: translated)
        if let summary = finding.summary { note(app, L("改动没学：", "Not learned: ") + summary) }
        for skipped in finding.skipped { note(app, L("没学：", "Not learned: ") + skipped) }
        for pair in finding.pairs { count(pair, app: app) }
    }

    // MARK: Counting and learning

    private func count(_ pair: Pair, app: String) {
        if rejected.contains(pair.key) {
            note(app, L("\(pair.display)：你删过，不再学", "\(pair.display): deleted before, not learned again"))
            return
        }
        if isInVocabulary(pair) {
            note(app, L("\(pair.display)：词汇里已经有了", "\(pair.display): already in the vocabulary"))
            pending.removeAll { $0.pair == pair }
            return
        }
        var candidate = pending.first { $0.pair == pair } ?? Candidate(pair: pair, count: 0, lastSeen: Date())
        candidate.count += 1
        candidate.lastSeen = Date()
        pending.removeAll { $0.pair == pair }
        if mode == .learn, candidate.count >= threshold {
            learn(pair, app: app, viaShortcut: false)
            return
        }
        pending.insert(candidate, at: 0)
        pending = Array(pending.prefix(100))
        let progress = mode == .learn ? L("第 \(candidate.count)/\(threshold) 次", "\(candidate.count) of \(threshold)") : L("第 \(candidate.count) 次，只记录", "seen \(candidate.count)×, record only")
        note(app, L("发现：", "Found: ") + "\(pair.display)（\(progress)）")
    }

    func accept(_ candidate: Candidate) {
        pending.removeAll { $0.id == candidate.id }
        learn(candidate.pair, app: "Voxlet", viaShortcut: true)
    }

    func dismiss(_ candidate: Candidate) {
        pending.removeAll { $0.id == candidate.id }
        if !rejected.contains(candidate.pair.key) { rejected.append(candidate.pair.key) }
    }

    private func learn(_ pair: Pair, app: String, viaShortcut: Bool) {
        guard let settings else { return }
        settings.vocabulary = Self.adding(pair, to: settings.vocabulary)
        learned.removeAll { $0 == pair }
        learned.insert(pair, at: 0)
        learned = Array(learned.prefix(300))
        note(app, L("已加入词汇：", "Added to vocabulary: ") + pair.display)
        if !viaShortcut { notify(pair) }
    }

    /// A vocabulary row was deleted: learned fixes it held are never learned again.
    func rowDeleted(from: String, to: String) {
        let sources = Self.sources(from)
        let gone = learned.filter { $0.to == to && ($0.from.isEmpty || sources.contains($0.from.lowercased())) }
        for pair in gone where !rejected.contains(pair.key) { rejected.append(pair.key) }
        learned.removeAll { gone.contains($0) }
    }

    /// Whether a vocabulary row came from learning, for the ✨ mark.
    func isLearned(from: String, to: String) -> Bool {
        let sources = Self.sources(from)
        return learned.contains { $0.to == to && ($0.from.isEmpty ? sources.isEmpty : sources.contains($0.from.lowercased())) }
    }

    func clearLog() {
        log = []
    }

    private func isInVocabulary(_ pair: Pair) -> Bool {
        guard let settings else { return false }
        return settings.vocabulary.contains { line in
            let (from, to) = Vocabulary.split(line)
            guard to == pair.to else { return false }
            return pair.from.isEmpty || Self.sources(from).contains(pair.from.lowercased())
        }
    }

    /// Adds the fix to the line for its correct spelling ("思维复, 死wift → Swift"), or as a new line.
    static func adding(_ pair: Pair, to lines: [String]) -> [String] {
        var lines = lines
        guard let index = lines.firstIndex(where: { Vocabulary.split($0).to == pair.to }) else {
            lines.append(pair.from.isEmpty ? pair.to : "\(pair.from) → \(pair.to)")
            return lines
        }
        guard !pair.from.isEmpty else { return lines }
        let (from, to) = Vocabulary.split(lines[index])
        if sources(from).contains(pair.from.lowercased()) { return lines }
        lines[index] = (from.isEmpty ? pair.from : "\(from), \(pair.from)") + " → " + to
        return lines
    }

    private static func sources(_ from: String) -> [String] {
        from.split(whereSeparator: { $0 == "," || $0 == "，" })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    private func note(_ app: String, _ message: String) {
        log.insert(LogEntry(date: Date(), app: app, message: message), at: 0)
        log = Array(log.prefix(200))
    }

    private func notify(_ pair: Pair) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = L("Voxlet 学会了一个词", "Voxlet learned a word")
            content.body = L("\(pair.display)。不对的话，在「词汇」里删掉它，以后不会再学。", "\(pair.display). If that's wrong, delete it under Vocabulary and it won't be learned again.")
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "learned-\(UUID().uuidString)", content: content, trigger: nil))
        }
    }

    // MARK: One-key fix

    /// Select the corrected word anywhere and press the shortcut: it is compared with the last dictation and added.
    /// Returns the message to show and its icon.
    func learnFromSelection() async -> (String, String) {
        guard settings != nil else { return ("", "") }
        let app = NSWorkspace.shared.frontmostApplication
        var selection: String?
        if let app {
            let reader = self.reader?.pid == app.processIdentifier ? self.reader! : FieldReader(pid: app.processIdentifier)
            let ownReader = reader !== self.reader
            selection = await Task.detached {
                if reader.enableWebAccess() { try? await Task.sleep(for: .milliseconds(400)) }
                return reader.selectedText()
            }.value
            if ownReader { DispatchQueue.global(qos: .utility).async { reader.restoreWebAccess() } }
        }
        if selection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            selection = await TextInserter.copySelection()
        }
        let word = (selection ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let appName = app?.localizedName ?? "?"
        guard !word.isEmpty else {
            return (L("先选中改好的词，再按 ⌃⌥V", "Select the corrected word first, then press ⌃⌥V"), "text.cursor")
        }
        guard word.count <= 30, !word.contains("\n") else {
            return (L("选中的太长了，只选改好的那个词", "That's too long; select just the corrected word"), "exclamationmark.triangle")
        }
        guard word.count >= 2 else {
            return (L("一个字太短，没法当词汇", "A single character is too short for the vocabulary"), "exclamationmark.triangle")
        }
        var pair = Pair(from: "", to: word)
        if let last = lastInserted, !last.translated, !last.text.contains(word),
           let source = CorrectionFinder.replacedPart(of: last.text, by: word) {
            pair.from = source
        }
        rejected.removeAll { $0 == pair.key }
        pending.removeAll { $0.pair.to == pair.to }
        if isInVocabulary(pair) {
            return (L("词汇里已经有「\(pair.display)」", "\"\(pair.display)\" is already in the vocabulary"), "checkmark.circle")
        }
        learn(pair, app: appName, viaShortcut: true)
        return (L("已加入词汇：", "Added to vocabulary: ") + pair.display, "text.badge.plus")
    }

    // MARK: Storage

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

/// A system-wide shortcut (⌃⌥V) that works in every app, registered with Carbon so it needs no extra permission.
final class LearnShortcut {
    var onPress: (() -> Void)?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    static let display = "⌃⌥V"

    func register() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let shortcut = Unmanaged<LearnShortcut>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { shortcut.onPress?() }
            return noErr
        }, 1, &spec, me, &handler)
        let id = EventHotKeyID(signature: OSType(0x56584C54), id: 1) // "VXLT"
        RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
    }
}
