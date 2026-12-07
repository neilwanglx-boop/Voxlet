import AppKit

/// A speech runtime bundled into the app: whisper.cpp runs Whisper.
enum EngineRuntime: String {
    case whisper

    var name: String { "whisper.cpp" }

    /// The engines that run on it, as shown in Settings.
    var engines: String { "Whisper" }

    /// The version the running app was built with (written into Info.plist by build.sh).
    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "VIWhisperVersion") as? String ?? "unknown"
    }

    fileprivate var repository: String { "ggml-org/whisper.cpp" }

    /// The release file the app is built from.
    fileprivate func assetName(tag: String) -> String { "whisper-\(tag)-xcframework.zip" }

    /// whisper.cpp builds are just "b5454".
    fileprivate func version(fromTag tag: String) -> String { tag }

    fileprivate func isLibraryTag(_ tag: String) -> Bool { true }

    fileprivate var fetchScript: String { "scripts/fetch-whisper.sh" }
    fileprivate var vendorItem: String { "whisper.framework" }

    fileprivate func key(_ base: String) -> String { base }
}

/// Keeps the bundled speech runtime of the selected engine current without anyone's help: finds a newer release,
/// builds a candidate app from the project source, benchmarks it against the running app with the same engine, and
/// offers it only if it's clearly faster. A new runtime can't simply be swapped in, because its C interface changes
/// between releases; the app is rebuilt.
@MainActor
final class EngineUpdater: ObservableObject {
    struct Candidate: Equatable {
        let runtime: EngineRuntime
        let tag: String
        let sha256: String
        /// The new whisper.framework folder.
        let libraryURL: URL
        let appURL: URL
        let oldSeconds: Double
        let newSeconds: Double

        var speedup: Double { oldSeconds / newSeconds }
        var percentFaster: Int { Int(((speedup - 1) * 100).rounded()) }
    }

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case preparing(tag: String, step: String)
        case ready(Candidate)
        case notFaster(tag: String, percent: Int)
        case needsManual(tag: String)
        case failed(String)
        case applying
    }

    struct Release {
        let tag: String
        let downloadURL: URL
        let sha256: String
    }

    /// Test hooks for the apply-and-relaunch path, which otherwise only runs when a genuinely faster release exists:
    /// VOICEINPUT_UPDATE_TEST_TAG evaluates that release even if it isn't newer; VOICEINPUT_UPDATE_ACCEPT_ANY skips the speed bar.
    private let testTag = ProcessInfo.processInfo.environment["VOICEINPUT_UPDATE_TEST_TAG"]
    private let acceptAny = ProcessInfo.processInfo.environment["VOICEINPUT_UPDATE_ACCEPT_ANY"] != nil

    /// Offer an update only when it is at least this much faster…
    private let requiredSpeedup = 1.10
    /// …and transcribes the benchmark clip at least this similarly.
    private let requiredSimilarity = 0.90

    @Published private(set) var state: State = .idle
    @Published var autoCheck: Bool {
        didSet { defaults.set(autoCheck, forKey: Key.autoCheck) }
    }
    /// Called once a faster candidate is ready, to notify the user.
    var onCandidateReady: ((Candidate) -> Void)?

    let projectURL = (Bundle.main.object(forInfoDictionaryKey: "VIProjectPath") as? String).map { URL(fileURLWithPath: $0) }

    private let defaults = UserDefaults.standard
    private enum Key {
        static let autoCheck = "engineAutoCheck"
        static let lastChecked = "engineLastChecked"
        static let evaluated = "engineEvaluatedTags"
    }

    static let workRoot: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VoiceInput/EngineUpdates", isDirectory: true)

    init() {
        defaults.register(defaults: [Key.autoCheck: true])
        autoCheck = defaults.bool(forKey: Key.autoCheck)
    }

    /// The runtime of the selected engine; nil for the Apple engine, which updates with macOS.
    var runtime: EngineRuntime? { Settings.shared.engine.runtime }

    var currentVersion: String { runtime?.currentVersion ?? "" }

    var lastChecked: Date? {
        runtime.flatMap { defaults.object(forKey: $0.key(Key.lastChecked)) as? Date }
    }

    var isBusy: Bool {
        switch state {
        case .checking, .preparing, .applying: return true
        default: return false
        }
    }

    var statusText: String {
        switch state {
        case .idle: return lastChecked.map { L("上次检查：", "Last checked: ") + $0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(InterfaceLanguage.locale)) } ?? L("还没有检查过", "Not checked yet")
        case .checking: return L("正在检查新版本…", "Checking for a new version…")
        case .upToDate: return L("已是最新版本", "Up to date")
        case .preparing(let tag, let step): return L("发现新版本 \(tag)，\(step)…", "Found \(tag): \(step)…")
        case .ready(let candidate): return L("新版本 \(candidate.tag) 快 \(candidate.percentFaster)%，可以更新", "\(candidate.tag) is \(candidate.percentFaster)% faster and ready to install")
        case .notFaster(let tag, let percent): return L("新版本 \(tag) 没有明显变快（\(percent >= 0 ? "快" : "慢") \(abs(percent))%），已跳过", "\(tag) isn't clearly faster (\(abs(percent))% \(percent >= 0 ? "faster" : "slower")); skipped")
        case .needsManual(let tag): return L("新版本 \(tag) 的接口有变化，需要手动适配", "\(tag) changed its interface and needs manual work")
        case .failed(let message): return L("检查失败：", "Check failed: ") + message
        case .applying: return L("正在更新…", "Updating…")
        }
    }

    /// The selected engine changed: what's shown belongs to the previous runtime unless a check is still running.
    func selectedEngineChanged() {
        guard !isBusy else { return }
        if case .ready(let candidate) = state, candidate.runtime == runtime { return }
        state = .idle
        objectWillChange.send()
    }

    /// Checks shortly after launch, then whenever a day has passed since the last check of the selected engine's runtime.
    func startSchedule() {
        // Candidates don't survive a relaunch, so anything left here (including a just-installed one) is spent.
        try? FileManager.default.removeItem(at: Self.workRoot)
        Task {
            try? await Task.sleep(for: .seconds(120))
            while !Task.isCancelled {
                if autoCheck, projectURL != nil, runtime != nil, lastChecked.map({ Date().timeIntervalSince($0) > 24 * 3600 }) ?? true {
                    await checkNow()
                }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    /// `forcing` evaluates a specific release even if it isn't newer (used to test the pipeline).
    func checkNow(forcing requestedTag: String? = nil) async {
        guard !isBusy, let runtime else { return }
        let tag = requestedTag ?? testTag
        guard let projectURL, FileManager.default.fileExists(atPath: projectURL.appendingPathComponent("build.sh").path) else {
            state = .failed(L("找不到项目源码文件夹，无法自动编译", "Can't find the project's source folder to build it"))
            return
        }
        state = .checking
        do {
            let release = try await Self.findRelease(for: runtime, tag: tag)
            defaults.set(Date(), forKey: runtime.key(Key.lastChecked))
            guard let release else {
                state = .upToDate
                return
            }
            // Compare the file, not the name: whisper.cpp's "v1.9.5" and "b5454" can be the same build.
            let pinned = Self.pinnedSHA256(in: projectURL.appendingPathComponent(runtime.fetchScript))
            let isCurrent = runtime.version(fromTag: release.tag) == runtime.currentVersion || release.sha256 == pinned
            guard tag != nil || !isCurrent else {
                state = .upToDate
                return
            }
            if tag == nil, let outcome = evaluated(runtime)[release.tag] {
                state = outcome
                return
            }
            try await prepare(release, runtime: runtime, projectURL: projectURL)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    // MARK: - Pipeline

    private func prepare(_ release: Release, runtime: EngineRuntime, projectURL: URL) async throws {
        let work = Self.workRoot.appendingPathComponent(runtime.rawValue + "-" + release.tag, isDirectory: true)
        try? FileManager.default.removeItem(at: work)
        let vendor = work.appendingPathComponent("Vendor", isDirectory: true)
        try FileManager.default.createDirectory(at: vendor, withIntermediateDirectories: true)

        state = .preparing(tag: release.tag, step: L("下载新引擎", "downloading"))
        let library = try await Self.downloadWhisper(release, into: vendor)
        try release.tag.write(to: vendor.appendingPathComponent("whisper.version"), atomically: true, encoding: .utf8)

        state = .preparing(tag: release.tag, step: L("编译新版本", "building"))
        let candidateApp = work.appendingPathComponent(Bundle.main.bundleURL.lastPathComponent)
        let environment = [
            "WHISPER_FRAMEWORK": library.path,
            "OUTPUT_APP": candidateApp.path,
        ]
        let buildStatus = try await Self.run(
            URL(fileURLWithPath: "/bin/bash"),
            [projectURL.appendingPathComponent("build.sh").path],
            environment: environment,
            log: work.appendingPathComponent("build.log")
        )
        guard buildStatus == 0 else {
            remember(.needsManual(tag: release.tag), for: release.tag, runtime: runtime)
            return
        }

        state = .preparing(tag: release.tag, step: L("测速对比", "benchmarking"))
        let arguments = ["--benchmark"]
        let executableName = Bundle.main.executableURL?.lastPathComponent ?? "Voxlet"
        let old = try await Self.benchmark(Bundle.main.executableURL!, arguments, log: work.appendingPathComponent("benchmark-old.log"))
        let new = try await Self.benchmark(candidateApp.appendingPathComponent("Contents/MacOS/" + executableName), arguments,
                                           log: work.appendingPathComponent("benchmark-new.log"))
        let candidate = Candidate(runtime: runtime, tag: release.tag, sha256: release.sha256, libraryURL: library,
                                  appURL: candidateApp, oldSeconds: old.seconds, newSeconds: new.seconds)

        if acceptAny || (candidate.speedup >= requiredSpeedup && TextStats.similarity(old.text, new.text) >= requiredSimilarity) {
            state = .ready(candidate)
            onCandidateReady?(candidate)
        } else {
            remember(.notFaster(tag: release.tag, percent: candidate.percentFaster), for: release.tag, runtime: runtime)
            try? FileManager.default.removeItem(at: work)
        }
    }

    /// Releases are judged once; a slower or incompatible version isn't rebuilt on every check.
    private func evaluated(_ runtime: EngineRuntime) -> [String: State] {
        let stored = defaults.dictionary(forKey: runtime.key(Key.evaluated)) as? [String: String] ?? [:]
        var result: [String: State] = [:]
        for (tag, value) in stored {
            if value == "needsManual" {
                result[tag] = .needsManual(tag: tag)
            } else if value.hasPrefix("notFaster:") {
                result[tag] = .notFaster(tag: tag, percent: Int(value.dropFirst("notFaster:".count)) ?? 0)
            }
        }
        return result
    }

    private func remember(_ outcome: State, for tag: String, runtime: EngineRuntime) {
        state = outcome
        var stored = defaults.dictionary(forKey: runtime.key(Key.evaluated)) as? [String: String] ?? [:]
        switch outcome {
        case .notFaster(_, let percent): stored[tag] = "notFaster:\(percent)"
        case .needsManual: stored[tag] = "needsManual"
        default: return
        }
        defaults.set(stored, forKey: runtime.key(Key.evaluated))
    }

    // MARK: - Finding releases

    /// Newest release that ships the file the app is built from, with a published checksum, or the one named `tag`.
    /// GitHub's API often refuses shared proxy addresses (60 requests an hour per address), so the public release
    /// pages are the fallback; they carry the same SHA-256 digests.
    nonisolated static func findRelease(for runtime: EngineRuntime, tag: String?) async throws -> Release? {
        if let release = try? await findReleaseWithAPI(for: runtime, tag: tag) { return release }
        return try await findReleaseOnPages(for: runtime, tag: tag)
    }

    nonisolated private static func findReleaseWithAPI(for runtime: EngineRuntime, tag: String?) async throws -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(runtime.repository)/releases?per_page=20")!, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw DownloadError.httpStatus(http.statusCode)
        }
        let releases = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        for release in releases {
            guard let name = release["tag_name"] as? String, runtime.isLibraryTag(name), tag == nil || name == tag else { continue }
            let assets = release["assets"] as? [[String: Any]] ?? []
            guard let asset = assets.first(where: { ($0["name"] as? String) == runtime.assetName(tag: name) }),
                  let urlString = asset["browser_download_url"] as? String, let url = URL(string: urlString),
                  let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") else { continue }
            return Release(tag: name, downloadURL: url, sha256: String(digest.dropFirst("sha256:".count)))
        }
        return nil
    }

    nonisolated private static func findReleaseOnPages(for runtime: EngineRuntime, tag: String?) async throws -> Release? {
        let base = "https://github.com/\(runtime.repository)/releases"
        var tags: [String]
        if let tag {
            tags = [tag]
        } else {
            let page = try await text(at: URL(string: base)!)
            var seen = Set<String>()
            tags = page.matches(of: #/releases/tag/([^"?#/]+)"/#).map { String($0.output.1) }
                .filter { runtime.isLibraryTag($0) && seen.insert($0).inserted }
        }
        for name in tags.prefix(8) {
            let asset = runtime.assetName(tag: name)
            let page = try await text(at: URL(string: "\(base)/expanded_assets/\(name)")!)
            guard let range = page.range(of: asset),
                  let digest = page[range.upperBound...].prefix(4000).firstMatch(of: #/sha256:([0-9a-f]{64})/#) else { continue }
            return Release(tag: name, downloadURL: URL(string: "\(base)/download/\(name)/\(asset)")!, sha256: String(digest.output.1))
        }
        return nil
    }

    nonisolated private static func text(at url: URL) async throws -> String {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 20))
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw DownloadError.httpStatus(http.statusCode)
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// The SHA256="…" line of a fetch script: the release file the project is built from.
    nonisolated static func pinnedSHA256(in script: URL) -> String? {
        guard let text = try? String(contentsOf: script, encoding: .utf8),
              let match = text.firstMatch(of: #/(?m)^SHA256="([0-9a-f]{64})"/#) else { return nil }
        return String(match.output.1)
    }

    // MARK: - Downloading

    /// Downloads and verifies the release, keeping only the Apple Silicon macOS framework.
    nonisolated static func downloadWhisper(_ release: Release, into vendor: URL) async throws -> URL {
        let zip = try await FileDownload(url: release.downloadURL) { _ in }.start()
        defer { try? FileManager.default.removeItem(at: zip) }
        try await ModelStore.verify(zip, sha256: release.sha256)

        let unpacked = vendor.deletingLastPathComponent().appendingPathComponent("unpacked", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: unpacked) }
        guard try await run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", zip.path, unpacked.path], log: nil) == 0 else {
            throw DownloadError.unpackFailed
        }
        let enumerator = FileManager.default.enumerator(at: unpacked, includingPropertiesForKeys: nil)
        var found: URL?
        while let url = enumerator?.nextObject() as? URL {
            if url.lastPathComponent == "whisper.framework", url.path.contains("macos-arm64") {
                found = url
                break
            }
        }
        guard let found else { throw DownloadError.unpackFailed }
        let binary = found.appendingPathComponent("Versions/A/whisper")
        let thinned = unpacked.appendingPathComponent("whisper-arm64")
        guard try await run(URL(fileURLWithPath: "/usr/bin/lipo"), [binary.path, "-thin", "arm64", "-output", thinned.path], log: nil) == 0 else {
            throw DownloadError.unpackFailed
        }
        try FileManager.default.removeItem(at: binary)
        try FileManager.default.moveItem(at: thinned, to: binary)
        let destination = vendor.appendingPathComponent("whisper.framework")
        try FileManager.default.moveItem(at: found, to: destination)
        return destination
    }

    // MARK: - Running

    /// Runs an app binary's `--benchmark` command and reads its JSON result.
    nonisolated static func benchmark(_ executable: URL, _ arguments: [String], log: URL) async throws -> (seconds: Double, text: String) {
        let status = try await run(executable, arguments, log: log)
        let output = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        guard status == 0,
              let line = output.split(separator: "\n").last(where: { $0.hasPrefix("{") }),
              let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let seconds = json["seconds"] as? Double, let text = json["text"] as? String else {
            let reason = output.split(separator: "\n").last(where: { $0.hasPrefix("失败") }).map(String.init)
            throw NSError(domain: "VoiceInput", code: 1, userInfo: [NSLocalizedDescriptionKey: reason ?? L("测速失败", "The benchmark failed")])
        }
        return (seconds, text)
    }

    /// Runs a tool at low priority, sending its output to `log` (a file, so a chatty build can't fill a pipe).
    nonisolated static func run(_ executable: URL, _ arguments: [String], environment: [String: String] = [:], log: URL?) async throws -> Int32 {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.qualityOfService = .utility
            if let log { FileManager.default.createFile(atPath: log.path, contents: nil) }
            let handle = log.flatMap { try? FileHandle(forWritingTo: $0) }
            process.standardOutput = handle ?? FileHandle.nullDevice
            process.standardError = handle ?? FileHandle.nullDevice
            process.terminationHandler = { finished in
                try? handle?.close()
                continuation.resume(returning: finished.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - Apply

    /// Moves the project onto the new runtime, swaps the running app for the candidate and relaunches.
    /// The candidate is signed with the same certificate, so macOS keeps its permissions.
    func applyUpdate() {
        guard case .ready(let candidate) = state, let projectURL else { return }
        state = .applying
        do {
            // Keep the source tree in step, so a manual ./build.sh produces the same engine.
            let vendor = projectURL.appendingPathComponent("Vendor").appendingPathComponent(candidate.runtime.vendorItem)
            try? FileManager.default.removeItem(at: vendor)
            try FileManager.default.copyItem(at: candidate.libraryURL, to: vendor)
            let script = projectURL.appendingPathComponent(candidate.runtime.fetchScript)
            try candidate.tag.write(to: projectURL.appendingPathComponent("Vendor/whisper.version"), atomically: true, encoding: .utf8)
            try Self.pin(script, ["TAG": candidate.tag, "SHA256": candidate.sha256])
            try Self.relaunch(replacing: Bundle.main.bundleURL, with: candidate.appURL)
        } catch {
            state = .failed(L("更新失败：", "Update failed: ") + error.localizedDescription)
        }
    }

    /// Points a fetch script at the new release (`NAME="value"` lines), for fresh checkouts.
    nonisolated static func pin(_ script: URL, _ values: [String: String]) throws {
        var text = try String(contentsOf: script, encoding: .utf8)
        for (name, value) in values {
            // The whole line, so a stale trailing comment ("# whisper.cpp v1.9.5") goes too.
            text = text.replacingOccurrences(of: "(?m)^\(name)=\"[^\"]*\".*$", with: "\(name)=\"\(value)\"", options: .regularExpression)
        }
        try text.write(to: script, atomically: true, encoding: .utf8)
    }

    /// A detached helper waits for this process to exit, replaces the bundle, then opens it again.
    nonisolated static func relaunch(replacing target: URL, with newApp: URL) throws {
        let script = """
        while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done
        /bin/rm -rf "$1" && /usr/bin/ditto "$2" "$1" || exit 1
        for attempt in 1 2 3 4 5 6 7 8 9 10; do /usr/bin/open "$1" && exit 0; /bin/sleep 0.5; done
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/bash")
        helper.arguments = ["-c", script, "relaunch", target.path, newApp.path]
        try helper.run()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
