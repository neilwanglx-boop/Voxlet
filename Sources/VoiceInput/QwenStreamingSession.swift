import Foundation

/// Real-time duplex WebSocket client for DashScope `qwen-audio-*-asr-flash-streaming`.
final class QwenStreamingSession: @unchecked Sendable {
    private let url: URL
    private let apiKey: String
    private let model: String
    private let localeIdentifier: String
    private let vocabulary: [String]
    private let taskID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    private let onPartial: @MainActor (String) -> Void
    private let lock = NSLock()

    private var urlSession: URLSession?
    private var webSocket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var started = false
    private var finishRequested = false
    private var finished = false
    private var cancelled = false
    private var pendingPCM = Data()
    private var pendingSendTask: Task<Void, Never>?
    private var finalSentences: [String] = []
    private var currentText = ""
    private var failure: Error?
    private var finishContinuation: CheckedContinuation<String, Error>?

    init(
        url: URL,
        apiKey: String,
        model: String,
        localeIdentifier: String,
        vocabulary: [String] = [],
        onPartial: @escaping @MainActor (String) -> Void
    ) {
        self.url = url
        self.apiKey = apiKey
        self.model = model
        self.localeIdentifier = localeIdentifier
        self.vocabulary = vocabulary
        self.onPartial = onPartial
    }

    func start() {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: request)
        lock.withLock {
            urlSession = session
            webSocket = task
        }
        task.resume()

        var parameters: [String: Any] = [
            "format": "pcm",
            "sample_rate": 16_000,
        ]
        if let lang = QwenCloudASREngine.languageCode(for: localeIdentifier) {
            parameters["language_hints"] = (lang == "zh") ? ["zh", "en"] : [lang]
        }
        var hotwords: [String: Int] = [:]
        var seen = Set<String>()
        for rawTerm in vocabulary {
            let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, term.count <= 32, seen.insert(term.lowercased()).inserted else { continue }
            hotwords[term] = 3
            if hotwords.count >= 50 { break }
        }
        if !hotwords.isEmpty {
            parameters["vocabulary"] = hotwords
        }

        let runTaskPayload: [String: Any] = [
            "header": [
                "action": "run-task",
                "task_id": taskID,
                "streaming": "duplex",
            ],
            "payload": [
                "task_group": "audio",
                "task": "asr",
                "function": "recognition",
                "model": model,
                "parameters": parameters,
                "input": [String: Any](),
            ],
        ]
        if let json = try? JSONSerialization.data(withJSONObject: runTaskPayload),
           let text = String(data: json, encoding: .utf8) {
            task.send(.string(text)) { _ in }
        }

        receiveTask = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    func append(samples: [Float]) {
        guard !samples.isEmpty else { return }
        let pcm = QwenCloudASREngine.encodePCM16(samples: samples)
        lock.withLock {
            guard !cancelled, !finished else { return }
            pendingPCM.append(pcm)
            guard started, let task = webSocket else { return }
            let chunks = Self.drainChunks(from: &pendingPCM)
            guard !chunks.isEmpty else { return }
            enqueueSendLocked {
                for chunk in chunks {
                    try? await task.send(.data(chunk))
                }
            }
        }
    }

    func finish(timeoutSeconds: Double = 8) async throws -> String {
        let initial = lock.withLock { () -> (Result<String, Error>?, Task<Void, Never>?) in
            if cancelled { return (.failure(CancellationError()), nil) }
            if let failure { return (.failure(failure), nil) }
            if finished { return (.success(assembledTextLocked()), nil) }
            finishRequested = true
            guard started, let task = webSocket else {
                return (nil, nil)
            }
            let chunks = Self.drainChunks(from: &pendingPCM, flushTail: true)
            let sendTask = enqueueSendLocked { [weak self] in
                for chunk in chunks {
                    try? await task.send(.data(chunk))
                }
                await self?.sendFinishTask(over: task)
            }
            return (nil, sendTask)
        }
        if let done = initial.0 {
            closeSocket()
            return try done.get()
        }
        await initial.1?.value

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            self?.fail(SpeechEngineError.timeout)
        }
        defer {
            timeoutTask.cancel()
            closeSocket()
        }

        return try await withCheckedThrowingContinuation { continuation in
            let immediate: Result<String, Error>? = lock.withLock {
                if cancelled { return .failure(CancellationError()) }
                if let failure { return .failure(failure) }
                if finished { return .success(assembledTextLocked()) }
                finishContinuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
            }
        }
    }

    func cancel() {
        let continuation = lock.withLock { () -> CheckedContinuation<String, Error>? in
            cancelled = true
            defer { finishContinuation = nil }
            return finishContinuation
        }
        continuation?.resume(throwing: CancellationError())
        closeSocket()
    }

    private func closeSocket() {
        receiveTask?.cancel()
        receiveTask = nil
        let (task, session, sendTask) = lock.withLock { () -> (URLSessionWebSocketTask?, URLSession?, Task<Void, Never>?) in
            defer {
                webSocket = nil
                urlSession = nil
                pendingSendTask = nil
            }
            return (webSocket, urlSession, pendingSendTask)
        }
        sendTask?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        session?.invalidateAndCancel()
    }

    @discardableResult
    private func enqueueSendLocked(_ operation: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let previous = pendingSendTask
        let next = Task {
            _ = await previous?.value
            await operation()
        }
        pendingSendTask = next
        return next
    }

    private func sendFinishTask(over task: URLSessionWebSocketTask) async {
        let finishPayload: [String: Any] = [
            "header": [
                "action": "finish-task",
                "task_id": taskID,
            ],
            "payload": [
                "input": [String: Any](),
            ],
        ]
        if let json = try? JSONSerialization.data(withJSONObject: finishPayload),
           let text = String(data: json, encoding: .utf8) {
            try? await task.send(.string(text))
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    handleServerText(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handleServerText(text)
                    }
                @unknown default:
                    break
                }
                let isDone = lock.withLock { finished || cancelled || failure != nil }
                if isDone { return }
            } catch {
                fail(error)
                return
            }
        }
    }

    private func handleServerText(_ raw: String) {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let header = json["header"] as? [String: Any],
              let event = header["event"] as? String else { return }

        switch event {
        case "task-started":
            lock.withLock {
                started = true
                let shouldFinish = finishRequested || finishContinuation != nil
                let chunks = Self.drainChunks(from: &pendingPCM, flushTail: shouldFinish)
                guard let task = webSocket, !chunks.isEmpty || shouldFinish else { return }
                enqueueSendLocked { [weak self] in
                    for chunk in chunks {
                        try? await task.send(.data(chunk))
                    }
                    if shouldFinish {
                        await self?.sendFinishTask(over: task)
                    }
                }
            }

        case "result-generated":
            guard let payload = json["payload"] as? [String: Any],
                  let output = payload["output"] as? [String: Any],
                  let sentence = output["sentence"] as? [String: Any] else { return }
            if (sentence["heartbeat"] as? Bool) == true { return }
            let text = (sentence["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let ended = (sentence["sentence_end"] as? Bool) ?? false

            let preview = lock.withLock { () -> String? in
                guard !cancelled else { return nil }
                if ended {
                    if !text.isEmpty { finalSentences.append(text) }
                    currentText = ""
                } else {
                    currentText = text
                }
                return assembledTextLocked()
            }
            if let preview, !preview.isEmpty {
                let onPartial = self.onPartial
                Task { @MainActor in onPartial(preview) }
            }

        case "task-finished":
            let (text, continuation) = lock.withLock { () -> (String, CheckedContinuation<String, Error>?) in
                finished = true
                defer { finishContinuation = nil }
                return (assembledTextLocked(), finishContinuation)
            }
            continuation?.resume(returning: text)

        case "task-failed":
            let msg = (header["error_message"] as? String)
                ?? ((json["payload"] as? [String: Any])?["message"] as? String)
                ?? L("实时语音流式任务失败", "Streaming recognition task failed")
            fail(QwenCloudASRError.network(msg))

        default:
            break
        }
    }

    private func fail(_ error: Error) {
        let continuation = lock.withLock { () -> CheckedContinuation<String, Error>? in
            if finished || cancelled { return nil }
            if failure == nil { failure = error }
            defer { finishContinuation = nil }
            return finishContinuation
        }
        continuation?.resume(throwing: error)
    }

    private func assembledTextLocked() -> String {
        let pieces = (finalSentences + (currentText.isEmpty ? [] : [currentText])).filter { !$0.isEmpty }
        return pieces.joined(separator: localeIdentifier.hasPrefix("zh") ? "" : " ")
    }

    private static func drainChunks(from buffer: inout Data, flushTail: Bool = false) -> [Data] {
        let chunkSize = 3_200 // 100 ms at 16 kHz mono 16-bit PCM
        var chunks: [Data] = []
        while buffer.count >= chunkSize {
            chunks.append(Data(buffer.prefix(chunkSize)))
            buffer.removeFirst(chunkSize)
        }
        if flushTail, !buffer.isEmpty {
            chunks.append(buffer)
            buffer.removeAll(keepingCapacity: false)
        }
        return chunks
    }
}
