import CryptoKit
import Foundation

/// One file of a downloadable model. `urls` are tried in order, e.g. a mirror reachable in mainland China first.
struct ModelFile {
    let name: String
    let urls: [URL]
    let sha256: String
    let byteCount: Int64
}

/// A model made of one or more verified files stored under `directory`.
protocol DownloadableModel {
    var title: String { get }
    var detail: String { get }
    /// Stable key for download state.
    var storageID: String { get }
    var directory: URL { get }
    var files: [ModelFile] { get }
}

extension DownloadableModel {
    var byteCount: Int64 { files.reduce(0) { $0 + $1.byteCount } }

    var sizeText: String {
        ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    var isDownloaded: Bool {
        files.allSatisfy { ModelStore.size(of: directory.appendingPathComponent($0.name)) == $0.byteCount }
    }
}

enum DownloadError: LocalizedError {
    case checksumMismatch
    case httpStatus(Int)
    case unpackFailed

    var errorDescription: String? {
        switch self {
        case .checksumMismatch: return L("文件校验失败，请重新下载", "The file failed its check; download it again")
        case .httpStatus(let code): return L("下载失败", "Download failed") + "（HTTP \(code)）"
        case .unpackFailed: return L("解压失败", "Couldn't unpack the download")
        }
    }
}

/// Downloads and deletes model files. Observable so Settings can show progress.
@MainActor
final class ModelStore: ObservableObject {
    nonisolated static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("VoiceInput/Models", isDirectory: true)
    }()

    /// Download progress (0…1) by `storageID`, for models currently downloading.
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var errors: [String: String] = [:]
    /// Bumped whenever files change, so views re-check `isDownloaded`.
    @Published private(set) var revision = 0
    /// Called after a model finishes downloading or is deleted.
    var onModelsChanged: (() -> Void)?

    private var tasks: [String: Task<Void, Never>] = [:]

    func download(_ model: any DownloadableModel) {
        let id = model.storageID
        guard tasks[id] == nil, !model.isDownloaded else { return }
        errors[id] = nil
        progress[id] = 0
        tasks[id] = Task {
            do {
                try await Self.fetch(model) { fraction in
                    Task { @MainActor in
                        if self.tasks[id] != nil { self.progress[id] = fraction }
                    }
                }
                finish(id)
                onModelsChanged?()
            } catch {
                if tasks[id] != nil, !(error is CancellationError) { errors[id] = error.localizedDescription }
                finish(id)
            }
        }
    }

    func cancel(_ model: any DownloadableModel) {
        tasks[model.storageID]?.cancel()
        tasks[model.storageID] = nil
        progress[model.storageID] = nil
    }

    nonisolated static var allDownloadableModels: [any DownloadableModel] {
        WhisperModel.allCases.map { $0 as any DownloadableModel }
    }

    /// Total bytes occupied by files in `Models/` (skipping hidden metadata files like `.DS_Store`).
    var localModelsDiskUsage: Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: Self.directory,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    var localModelsSizeText: String {
        ByteCountFormatter.string(fromByteCount: localModelsDiskUsage, countStyle: .file)
    }

    func deleteAllLocalModels() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        progress.removeAll()
        errors.removeAll()
        if let items = try? FileManager.default.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil) {
            for item in items {
                try? FileManager.default.removeItem(at: item)
            }
        }
        revision += 1
        onModelsChanged?()
    }

    func delete(_ model: any DownloadableModel) {
        for file in model.files {
            try? FileManager.default.removeItem(at: model.directory.appendingPathComponent(file.name))
        }
        if model.directory != Self.directory {
            try? FileManager.default.removeItem(at: model.directory)
        }
        revision += 1
        onModelsChanged?()
    }

    private func finish(_ id: String) {
        tasks[id] = nil
        progress[id] = nil
        revision += 1
    }

    /// Folders of models the app no longer uses (2025-09-09 SenseVoice, Fun-ASR-Nano, and removed local SenseVoice/Qwen3).
    nonisolated private static let obsoleteStorageIDs = [
        "sensevoice-int8-2025-09-09",
        "funasr-nano-int8-2025-12-30",
        "sensevoice-int8-2024-07-17",
        "qwen3-asr-0.6b-int8-2026-03-25",
    ]

    nonisolated static func removeObsoleteModels() {
        for id in obsoleteStorageIDs {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(id, isDirectory: true))
        }
    }

    /// Downloads every missing file of `model`, verifying each and trying its URLs in order.
    nonisolated static func fetch(_ model: any DownloadableModel, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: model.directory, withIntermediateDirectories: true)
        let total = Double(model.byteCount)
        var done: Int64 = 0
        for file in model.files {
            let destination = model.directory.appendingPathComponent(file.name)
            if size(of: destination) != file.byteCount {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await fetch(file, to: destination) { [done] fraction in
                    onProgress((Double(done) + fraction * Double(file.byteCount)) / total)
                }
            }
            done += file.byteCount
        }
        onProgress(1)
    }

    nonisolated private static func fetch(_ file: ModelFile, to destination: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        var lastError: Error = DownloadError.httpStatus(0)
        for url in file.urls {
            do {
                let download = FileDownload(url: url, onProgress: onProgress)
                let temporary = try await withTaskCancellationHandler {
                    try await download.start()
                } onCancel: {
                    download.cancel()
                }
                try await verify(temporary, sha256: file.sha256)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: temporary, to: destination)
                return
            } catch {
                if Task.isCancelled { throw CancellationError() }
                lastError = error
            }
        }
        throw lastError
    }

    /// Streams the file through SHA-256 off the main thread; a file that doesn't match is deleted.
    nonisolated static func verify(_ url: URL, sha256 expected: String) async throws {
        guard try await sha256(of: url) == expected else {
            try? FileManager.default.removeItem(at: url)
            throw DownloadError.checksumMismatch
        }
    }

    nonisolated static func sha256(of url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    nonisolated static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? nil
    }
}

/// One URLSession download with progress; the file is moved out of URLSession's temp area before it's deleted.
final class FileDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let url: URL
    private let onProgress: @Sendable (Double) -> Void
    private var session: URLSession?
    private var continuation: CheckedContinuation<URL, Error>?
    private var savedFile: URL?
    private let lock = NSLock()

    init(url: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.url = url
        self.onProgress = onProgress
    }

    func start() async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { self.continuation = continuation }
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            self.session = session
            session.downloadTask(with: url).resume()
        }
    }

    func cancel() {
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            resume(.failure(DownloadError.httpStatus(http.statusCode)))
            return
        }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("voiceinput-\(UUID().uuidString).download")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            lock.withLock { savedFile = destination }
        } catch {
            resume(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            resume(.failure(error))
        } else if let file = lock.withLock({ savedFile }) {
            resume(.success(file))
        }
        session.finishTasksAndInvalidate()
    }

    private func resume(_ result: Result<URL, Error>) {
        let continuation = lock.withLock { () -> CheckedContinuation<URL, Error>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }
}
