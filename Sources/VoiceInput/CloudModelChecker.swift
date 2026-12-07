import Foundation

/// Checks Alibaba DashScope's live model catalog for newer HTTP-compatible Qwen ASR models, verifies that a
/// candidate actually works with the user's API key on a short test clip, and refreshes Qwen text models.
@MainActor
final class CloudModelChecker: ObservableObject {
    struct Candidate: Equatable {
        let modelID: String
        let seconds: Double
        let sampleText: String
    }

    enum State: Equatable {
        case idle
        case checking
        case verifying(String)
        case upToDate
        case available(Candidate)
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var availableASRModels: [String]
    @Published private(set) var availableTextModels: [String]
    @Published var autoCheck: Bool {
        didSet { defaults.set(autoCheck, forKey: Key.autoCheck) }
    }

    var onCandidateReady: ((Candidate) -> Void)?

    private let defaults = UserDefaults.standard
    private enum Key {
        static let autoCheck = "cloudModelAutoCheck"
        static let lastChecked = "cloudModelLastChecked"
        static let cachedASR = "cloudCachedASRModels"
        static let cachedText = "cloudCachedTextModels"
        static let dismissed = "cloudDismissedASRModels"
    }

    init() {
        defaults.register(defaults: [Key.autoCheck: true])
        autoCheck = defaults.bool(forKey: Key.autoCheck)
        let savedASR = defaults.stringArray(forKey: Key.cachedASR) ?? []
        let savedText = defaults.stringArray(forKey: Key.cachedText) ?? []
        availableASRModels = Self.mergedModels(savedASR, defaults: DashScopeConfig.suggestedASRModels, asr: true)
        availableTextModels = Self.mergedModels(savedText, defaults: DashScopeConfig.suggestedTextModels, asr: false)
    }

    var lastChecked: Date? {
        defaults.object(forKey: Key.lastChecked) as? Date
    }

    private var dismissedModels: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.dismissed) ?? []) }
        set { defaults.set(Array(newValue), forKey: Key.dismissed) }
    }

    var isBusy: Bool {
        switch state {
        case .checking, .verifying: return true
        default: return false
        }
    }

    var statusText: String {
        switch state {
        case .idle:
            return lastChecked.map {
                L("上次检查：", "Last checked: ")
                    + $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(InterfaceLanguage.locale))
            } ?? L("还没有检查过", "Not checked yet")
        case .checking:
            return L("正在查询阿里云百炼最新模型列表…", "Checking Alibaba DashScope for newer models…")
        case .verifying(let id):
            return L("发现候选新模型 \(id)，正在实测可用性…", "Found \(id), verifying with a test clip…")
        case .upToDate:
            return L("当前已是最新可用语音模型", "You're using the latest available speech model")
        case .available(let candidate):
            return String(format: L("发现更新的语音模型 %@（实测 %.1f 秒）", "Newer speech model %@ available (%.1f s)"),
                          candidate.modelID, candidate.seconds)
        case .failed(let message):
            return L("检查失败：", "Check failed: ") + message
        }
    }

    func startSchedule() {
        Task {
            try? await Task.sleep(for: .seconds(90))
            while !Task.isCancelled {
                if autoCheck,
                   Settings.shared.engine == .qwenCloud,
                   AI.hasKey(for: .qwen),
                   lastChecked.map({ Date().timeIntervalSince($0) > 24 * 3600 }) ?? true {
                    await checkNow(automatic: true)
                }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    func checkNow(automatic: Bool = false) async {
        guard !isBusy else { return }
        guard AI.hasKey(for: .qwen) else {
            if !automatic {
                state = .failed(L("请先填写千问 API 密钥", "Add your Qwen API key first"))
            }
            return
        }

        state = .checking
        do {
            let entries = try await DashScopeModelCatalog.fetchAllModels()
            let asr = DashScopeModelCatalog.filterASRModels(entries)
            let text = DashScopeModelCatalog.filterTextModels(entries)

            let mergedASR = Self.mergedModels(asr, defaults: DashScopeConfig.suggestedASRModels, asr: true)
            let mergedText = Self.mergedModels(text, defaults: DashScopeConfig.suggestedTextModels, asr: false)
            availableASRModels = mergedASR
            availableTextModels = mergedText
            defaults.set(mergedASR, forKey: Key.cachedASR)
            defaults.set(mergedText, forKey: Key.cachedText)
            defaults.set(Date(), forKey: Key.lastChecked)

            let currentModel = DashScopeConfig.asrModel
            let dismissed = dismissedModels
            let candidates = asr.filter { id in
                DashScopeModelCatalog.isNewerASR(id, than: currentModel) && (!automatic || !dismissed.contains(id))
            }
            let hasBenchmark = Bundle.main.url(forResource: "benchmark", withExtension: "m4a") != nil

            for id in candidates.prefix(3) {
                state = .verifying(id)
                if let result = try? await QwenCloudASREngine.testModel(id),
                   !hasBenchmark || !result.text.isEmpty {
                    let candidate = Candidate(modelID: id, seconds: result.seconds, sampleText: result.text)
                    state = .available(candidate)
                    onCandidateReady?(candidate)
                    return
                }
            }
            state = .upToDate
        } catch {
            if automatic {
                state = .idle
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func apply(_ candidate: Candidate) {
        Settings.shared.qwenASRModel = candidate.modelID
        var dismissed = dismissedModels
        dismissed.remove(candidate.modelID)
        dismissedModels = dismissed
        state = .upToDate
    }

    func dismiss(_ candidate: Candidate) {
        var dismissed = dismissedModels
        dismissed.insert(candidate.modelID)
        dismissedModels = dismissed
        state = .idle
    }

    func selectedModelChanged() {
        if case .available(let candidate) = state,
           !DashScopeModelCatalog.isNewerASR(candidate.modelID, than: DashScopeConfig.asrModel) {
            state = .upToDate
        }
    }

    private static func mergedModels(_ fetched: [String], defaults: [String], asr: Bool) -> [String] {
        if asr {
            let entries = (fetched + defaults).map { DashScopeModelCatalog.ModelEntry(id: $0, created: nil) }
            let filtered = DashScopeModelCatalog.filterASRModels(entries)
            return filtered.isEmpty ? defaults : filtered
        }
        var seen = Set<String>()
        var result: [String] = []
        for id in fetched + defaults {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}
