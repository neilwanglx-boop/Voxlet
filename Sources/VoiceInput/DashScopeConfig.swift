import Foundation

enum DashScopeRegion: String, CaseIterable, Identifiable {
    case china
    case singapore
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .china: return L("中国内地（北京）", "China Mainland (Beijing)")
        case .singapore: return L("国际（新加坡）", "International (Singapore)")
        case .custom: return L("自定义地址", "Custom URL")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .china: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .singapore: return "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
        case .custom: return ""
        }
    }
}

enum DashScopeConfig {
    static let regionKey = "dashScopeRegion"
    static let customBaseURLKey = "dashScopeCustomBaseURL"
    static let asrModelKey = "qwenASRModel"
    static let textModelKey = "qwenTextModel"

    static let defaultASRModel = "qwen-audio-3.1-asr-flash"
    static let suggestedASRModels = ["qwen-audio-3.1-asr-flash", "qwen3-asr-flash"]
    static let defaultTextModel = "qwen3.8-flash"
    static let suggestedTextModels = ["qwen3.8-flash", "qwen3.7-flash", "qwen3.6-flash", "qwen3.5-flash", "qwen-flash", "qwen-plus", "qwen3.8-max"]

    static var region: DashScopeRegion {
        DashScopeRegion(rawValue: UserDefaults.standard.string(forKey: regionKey) ?? "") ?? .china
    }

    static var customBaseURL: String {
        UserDefaults.standard.string(forKey: customBaseURLKey) ?? ""
    }

    static var asrModel: String {
        let chosen = UserDefaults.standard.string(forKey: asrModelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return chosen.isEmpty ? defaultASRModel : chosen
    }

    static var textModel: String {
        let chosen = UserDefaults.standard.string(forKey: textModelKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return chosen.isEmpty ? defaultTextModel : chosen
    }

    static var chatCompletionsURL: URL {
        let fallback = URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions")!
        let raw = (region == .custom ? customBaseURL : region.defaultBaseURL)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var trimmed = raw
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty,
              let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              parsed.host != nil else {
            return fallback
        }
        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed) ?? fallback
        }
        return URL(string: trimmed + "/chat/completions") ?? fallback
    }

    static var hostURL: URL {
        let fallback = URL(string: "https://dashscope.aliyuncs.com/")!
        guard var components = URLComponents(url: chatCompletionsURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme,
              let host = components.host, !host.isEmpty else {
            return fallback
        }
        components.scheme = scheme
        components.host = host
        components.path = "/"
        components.query = nil
        components.fragment = nil
        return components.url ?? fallback
    }

    static var compatibleModelsURL: URL {
        let fallback = URL(string: "https://dashscope.aliyuncs.com/compatible-mode/v1/models")!
        var urlString = chatCompletionsURL.absoluteString
        if urlString.hasSuffix("/chat/completions") {
            urlString = String(urlString.dropLast("/chat/completions".count)) + "/models"
            return URL(string: urlString) ?? fallback
        }
        return fallback
    }

    static var nativeModelsURL: URL {
        hostURL.appendingPathComponent("api/v1/models")
    }

    static var nativeMultimodalURL: URL {
        hostURL.appendingPathComponent("api/v1/services/aigc/multimodal-generation/generation")
    }

    static var nativeWebSocketURL: URL {
        let fallback = URL(string: "wss://dashscope.aliyuncs.com/api-ws/v1/inference")!
        guard var components = URLComponents(url: hostURL, resolvingAgainstBaseURL: false) else {
            return fallback
        }
        components.scheme = (hostURL.scheme?.lowercased() == "http") ? "ws" : "wss"
        components.path = "/api-ws/v1/inference"
        components.query = nil
        components.fragment = nil
        return components.url ?? fallback
    }
}

enum DashScopeModelCatalog {
    struct ModelEntry: Equatable, Sendable {
        let id: String
        let created: Int?
    }

    private static let excludedASRSubstrings = [
        "realtime", "streaming", "filetrans", "message", "aligner", "forced", "tts", "embedding", "rerank", "omni"
    ]

    private static let excludedTextSubstrings = [
        "asr", "audio", "tts", "omni", "vl", "image", "video", "realtime", "streaming", "filetrans", "message",
        "embedding", "rerank", "coder", "math", "mt-", "ocr", "caption", "character", "translate", "guard", "sft",
        "long", "deep-research"
    ]

    static func fetchAllModels() async throws -> [ModelEntry] {
        guard let key = AI.key(for: .qwen) else { throw AIError.missingKey }
        let compatibleURL = DashScopeConfig.compatibleModelsURL
        let nativeURL = DashScopeConfig.nativeModelsURL

        var merged: [String: ModelEntry] = [:]
        var anySucceeded = false
        var lastError: Error = AIError.unusableResult

        do {
            let compatible = try await fetchCompatibleModels(url: compatibleURL, key: key)
            anySucceeded = true
            merge(compatible, into: &merged)
        } catch {
            lastError = error
        }

        for queryName in ["asr", "qwen"] {
            do {
                let native = try await fetchNativeModels(baseURL: nativeURL, nameQuery: queryName, key: key)
                anySucceeded = true
                merge(native, into: &merged)
            } catch {
                lastError = error
            }
        }

        if anySucceeded {
            return Array(merged.values)
        }
        throw lastError
    }

    private static func merge(_ entries: [ModelEntry], into map: inout [String: ModelEntry]) {
        for entry in entries {
            let trimmed = entry.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if let existing = map[key] {
                let created = maxOptional(existing.created, entry.created)
                map[key] = ModelEntry(id: existing.id, created: created)
            } else {
                map[key] = ModelEntry(id: trimmed, created: entry.created)
            }
        }
    }

    private static func maxOptional(_ a: Int?, _ b: Int?) -> Int? {
        switch (a, b) {
        case (.some(let x), .some(let y)): return max(x, y)
        case (.some(let x), .none): return x
        case (.none, .some(let y)): return y
        case (.none, .none): return nil
        }
    }

    private static func fetchCompatibleModels(url: URL, key: String) async throws -> [ModelEntry] {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await fetchData(request: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw AIError.http(.qwen, status, AI.errorMessage(in: data)) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["data"] as? [[String: Any]] else {
            throw AIError.unusableResult
        }
        return items.compactMap { item in
            guard let id = item["id"] as? String, !id.isEmpty else { return nil }
            return ModelEntry(id: id, created: item["created"] as? Int)
        }
    }

    private static func fetchNativeModels(baseURL: URL, nameQuery: String, key: String) async throws -> [ModelEntry] {
        var collected: [ModelEntry] = []
        let pageSize = 100
        for pageNo in 1...3 {
            guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
                throw AIError.unusableResult
            }
            components.queryItems = [
                URLQueryItem(name: "name", value: nameQuery),
                URLQueryItem(name: "page_size", value: String(pageSize)),
                URLQueryItem(name: "page_no", value: String(pageNo)),
            ]
            guard let pageURL = components.url else { throw AIError.unusableResult }
            var request = URLRequest(url: pageURL, timeoutInterval: 15)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (data, response) = try await fetchData(request: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw AIError.http(.qwen, status, AI.errorMessage(in: data)) }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let output = json["output"] as? [String: Any],
                  let models = output["models"] as? [[String: Any]] else {
                throw AIError.unusableResult
            }
            for item in models {
                let rawID = (item["model"] as? String)
                    ?? (item["model_id"] as? String)
                    ?? (item["id"] as? String)
                guard let id = rawID, !id.isEmpty else { continue }
                let created = (item["created"] as? Int) ?? (item["gmt_create"] as? Int)
                collected.append(ModelEntry(id: id, created: created))
            }
            let total = output["total"] as? Int ?? models.count
            if models.isEmpty || pageNo * pageSize >= total { break }
        }
        return collected
    }

    private static func fetchData(request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await withTimeout(seconds: 15) { [request] in
                try await URLSession.shared.data(for: request)
            }
        } catch SpeechEngineError.timeout {
            throw AIError.network(.qwen, L("15 秒内没有回应", "no reply within 15 s"))
        } catch {
            throw AIError.network(.qwen, error.localizedDescription)
        }
    }

    static func versionTuple(of modelID: String) -> (major: Int, minor: Int, patch: Int) {
        let lower = baseName(of: modelID).lowercased()
        guard let match = lower.firstMatch(of: #/^qwen(?:-(?:audio|asr))?-?(\d{1,2})(?:\.(\d{1,2}))?(?:\.(\d{1,2}))?(?![0-9b])/#),
              let major = Int(match.output.1),
              major < 20 else {
            return (0, 0, 0)
        }
        let minor = match.output.2.flatMap { Int($0) } ?? 0
        let patch = match.output.3.flatMap { Int($0) } ?? 0
        return (major, minor, patch)
    }

    static func dateSuffix(of modelID: String) -> String? {
        guard let match = modelID.firstMatch(of: #/-(\d{4}-\d{2}-\d{2})$/#) else { return nil }
        return String(match.output.1)
    }

    static func baseName(of modelID: String) -> String {
        var result = modelID
        if let range = result.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) {
            result.removeSubrange(range)
        } else if let range = result.range(of: #"-\d{4}$"#, options: .regularExpression) {
            result.removeSubrange(range)
        }
        return result
    }

    static func isNewerASR(_ candidate: String, than current: String) -> Bool {
        if candidate.caseInsensitiveCompare(current) == .orderedSame { return false }
        let c = versionTuple(of: candidate)
        let cur = versionTuple(of: current)
        if c.major != cur.major { return c.major > cur.major }
        if c.minor != cur.minor { return c.minor > cur.minor }
        if c.patch != cur.patch { return c.patch > cur.patch }
        if baseName(of: candidate).caseInsensitiveCompare(baseName(of: current)) == .orderedSame,
           let cDate = dateSuffix(of: candidate),
           let curDate = dateSuffix(of: current) {
            return cDate > curDate
        }
        return false
    }

    static func filterASRModels(_ entries: [ModelEntry]) -> [String] {
        let matched = entries.filter { entry in
            let lower = entry.id.lowercased()
            return lower.hasPrefix("qwen")
                && lower.contains("asr")
                && !excludedASRSubstrings.contains { lower.contains($0) }
        }
        let collapsed = collapseSnapshots(matched)
        return collapsed.sorted { lhs, rhs in
            let lv = versionTuple(of: lhs.id), rv = versionTuple(of: rhs.id)
            if lv != rv { return compareVersion(lv, rv) }
            let la = lhs.id.lowercased().contains("audio") ? 1 : 0
            let ra = rhs.id.lowercased().contains("audio") ? 1 : 0
            if la != ra { return la > ra }
            let lc = lhs.created ?? 0, rc = rhs.created ?? 0
            if lc != rc { return lc > rc }
            let ld = dateSuffix(of: lhs.id) ?? "", rd = dateSuffix(of: rhs.id) ?? ""
            if ld != rd { return ld > rd }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }.map(\.id)
    }

    static func filterTextModels(_ entries: [ModelEntry]) -> [String] {
        let matched = entries.filter { entry in
            let lower = entry.id.lowercased()
            return lower.hasPrefix("qwen")
                && !excludedTextSubstrings.contains { lower.contains($0) }
        }
        let collapsed = collapseSnapshots(matched)
        let sorted = collapsed.sorted { lhs, rhs in
            let lv = versionTuple(of: lhs.id), rv = versionTuple(of: rhs.id)
            if lv != rv { return compareVersion(lv, rv) }
            let lf = lhs.id.lowercased().contains("flash") ? 1 : 0
            let rf = rhs.id.lowercased().contains("flash") ? 1 : 0
            if lf != rf { return lf > rf }
            let lc = lhs.created ?? 0, rc = rhs.created ?? 0
            if lc != rc { return lc > rc }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }.map(\.id)
        let preferred = DashScopeConfig.defaultTextModel
        return sorted.contains(preferred) ? [preferred] + sorted.filter { $0 != preferred } : sorted
    }

    private static func collapseSnapshots(_ entries: [ModelEntry]) -> [ModelEntry] {
        var uniqueByLower: [String: ModelEntry] = [:]
        merge(entries, into: &uniqueByLower)
        let allIDs = Set(uniqueByLower.keys)
        return uniqueByLower.values.filter { entry in
            let base = baseName(of: entry.id).lowercased()
            return base == entry.id.lowercased() || !allIDs.contains(base)
        }
    }

    private static func compareVersion(_ lhs: (major: Int, minor: Int, patch: Int), _ rhs: (major: Int, minor: Int, patch: Int)) -> Bool {
        if lhs.major != rhs.major { return lhs.major > rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor > rhs.minor }
        return lhs.patch > rhs.patch
    }
}
