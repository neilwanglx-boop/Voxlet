import AVFoundation
import Foundation

enum QwenCloudASRError: LocalizedError {
    case missingKey
    case http(Int, String?, model: String)
    case network(String)
    case unusableResult

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return L("还没有填写千问 API 密钥，请先在设置里填写", "No Qwen API key yet; add one in Settings")
        case .http(let code, let message, let model):
            let summary: String
            switch code {
            case 401:
                summary = L("千问 API 密钥无效", "The Qwen API key is invalid")
            case 402:
                summary = L("千问账户余额不足", "Your Qwen balance has run out")
            case 404:
                summary = L("找不到语音识别模型 \(model)，或这个密钥没有使用权限",
                            "Can't find speech model \(model), or this key has no access to it")
            case 429:
                summary = L("千问请求太频繁或额度已用完", "Too many Qwen requests, or its quota is used up")
            default:
                summary = L("千问语音服务返回错误", "Qwen speech service returned an error") + "（HTTP \(code)）"
            }
            return message.map { summary + "：" + $0.prefix(160) } ?? summary
        case .network(let message):
            return L("无法连接千问语音服务：", "Can't reach Qwen speech service: ") + message
        case .unusableResult:
            return L("千问语音服务返回结果异常", "Unexpected reply from Qwen speech service")
        }
    }
}

/// Online speech recognition using Alibaba DashScope (`qwen-audio-3.1-asr-flash` / `qwen3-asr-flash`).
/// Supports live WebSocket streaming preview (`-streaming`) with seamless automatic fallback to HTTP.
@MainActor
final class QwenCloudASREngine: LocalSpeechEngine {
    /// Overrides `DashScopeConfig.asrModel` when testing a candidate model.
    var modelOverride: String?
    /// Overrides `Settings.shared.cloudStreaming` for CLI testing.
    var streamingOverride: Bool?

    private var streamingSession: QwenStreamingSession?
    private var streamingFeedTask: Task<Void, Never>?
    private var streamingCursor = 0
    private var streamingVocabulary: [String] = []

    override var isReady: Bool { AI.hasKey(for: .qwen) }

    /// Cap each HTTP request at 60 s (≈1.92 MB WAV / ≈2.56 MB Base64), comfortably within DashScope's short-audio limits.
    override var maximumInputSamples: Int? { 60 * 16_000 }

    /// Cloud models handle full-sentence context well, so long-dictation chunks can be much larger than Whisper's.
    override var chunkThresholdSeconds: Int { chunkProcessor == nil ? 45 : 30 }
    override var minimumChunkSeconds: Int { chunkProcessor == nil ? 30 : 20 }
    override var allowsBackgroundChunking: Bool { streamingSession == nil }

    var streamingEnabled: Bool {
        streamingOverride ?? (Settings.shared.cloudStreaming && DashScopeConfig.region != .custom)
    }

    static func streamingModel(for modelID: String) -> String? {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasSuffix("-streaming") { return modelID }
        if lower.hasPrefix("qwen-audio-"), lower.hasSuffix("-asr-flash") {
            return modelID + "-streaming"
        }
        return nil
    }

    /// Opens the TLS connection while the user is still speaking so the request on release skips the handshake.
    static func warm() {
        guard AI.hasKey(for: .qwen) else { return }
        let host = DashScopeConfig.hostURL
        Task.detached(priority: .utility) {
            var request = URLRequest(url: host, timeoutInterval: 5)
            request.httpMethod = "HEAD"
            _ = try? await URLSession.shared.data(for: request)
        }
    }

    override func start(
        vocabulary: [String],
        onPartial: @escaping @MainActor (String) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        stopStreaming()
        try super.start(vocabulary: vocabulary, onPartial: onPartial, onLevel: onLevel)
        streamingVocabulary = vocabulary

        let activeModel = modelOverride ?? DashScopeConfig.asrModel
        guard streamingEnabled,
              let key = AI.key(for: .qwen),
              let streamModel = Self.streamingModel(for: activeModel) else {
            return
        }

        let session = QwenStreamingSession(
            url: DashScopeConfig.nativeWebSocketURL,
            apiKey: key,
            model: streamModel,
            localeIdentifier: localeIdentifier,
            vocabulary: vocabulary,
            onPartial: onPartial
        )
        session.start()
        streamingSession = session
        streamingCursor = 0
        streamingFeedTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard let self, let active = self.streamingSession, active === session else { return }
                let total = self.activeSampleCount
                if total > self.streamingCursor {
                    let slice = self.activeSamples(in: self.streamingCursor..<total)
                    self.streamingCursor = total
                    active.append(samples: slice)
                }
            }
        }
    }

    override func finish() async throws -> String {
        guard let session = streamingSession else {
            return try await super.finish()
        }
        streamingFeedTask?.cancel()
        streamingFeedTask = nil
        let (samples, startupDelay) = stopActiveRecorder()
        let vocab = streamingVocabulary
        let locale = localeIdentifier
        let cursor = streamingCursor
        streamingSession = nil
        streamingCursor = 0

        if cursor < samples.count {
            session.append(samples: Array(samples[cursor...]))
        }
        // Pad 200 ms of trailing silence so server VAD flushes the final syllable cleanly.
        session.append(samples: [Float](repeating: 0, count: 3_200))
        let streamedRaw = (try? await session.finish(timeoutSeconds: 8)) ?? ""
        let trimmed = Self.trimSilence(samples)
        guard trimmed.count > 16_000 * 3 / 10, Self.rms(trimmed) > 0.003 else {
            resetSession()
            return ""
        }

        if !streamedRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var text = TranscriptCleaner.clean(streamedRaw, localeIdentifier: locale, vocabulary: vocab, lowercaseCapitals: false)
            if locale == "zh-CN" {
                text = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
            }
            if !text.isEmpty, let chunkProcessor {
                onStatus?(L("正在 AI 校对…", "AI proofreading…"))
                text = await chunkProcessor(text, true)
            }
            setLastPieceCount(text.isEmpty ? 0 : 1)
            let final = Self.endingSentence(text, localeIdentifier: locale)
            recordDiagnosticsIfEnabled(samples, startupDelay: startupDelay, text: final)
            resetSession()
            return final
        }

        // Seamless fallback to HTTP using the full captured audio buffer if WebSocket failed or returned empty.
        resetSession()
        let final = try await transcribeSavedSamples(samples, vocabulary: vocab)
        recordDiagnosticsIfEnabled(samples, startupDelay: startupDelay, text: final)
        return final
    }

    override func cancel() {
        stopStreaming()
        super.cancel()
    }

    private func stopStreaming() {
        streamingFeedTask?.cancel()
        streamingFeedTask = nil
        streamingSession?.cancel()
        streamingSession = nil
        streamingCursor = 0
    }

    /// Plays an audio file at speaking speed over the live WebSocket streaming pipeline (used by `--stream` CLI).
    func simulateStreaming(
        fileAt url: URL,
        vocabulary: [String] = [],
        onPartial: @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> (text: String, waitAfterRelease: TimeInterval) {
        guard let key = AI.key(for: .qwen) else { throw QwenCloudASRError.missingKey }
        let activeModel = modelOverride ?? DashScopeConfig.asrModel
        guard let streamModel = Self.streamingModel(for: activeModel) else {
            return try await simulateDictation(fileAt: url, vocabulary: vocabulary, onPartial: onPartial)
        }
        let file = try AVAudioFile(forReading: url)
        let recorder = PCMRecorder()
        let chunkFrames = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        let session = QwenStreamingSession(
            url: DashScopeConfig.nativeWebSocketURL,
            apiKey: key,
            model: streamModel,
            localeIdentifier: localeIdentifier,
            vocabulary: vocabulary,
            onPartial: onPartial
        )
        session.start()

        var cursor = 0
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkFrames) else { break }
            try file.read(into: buffer, frameCount: chunkFrames)
            if buffer.frameLength == 0 { break }
            recorder.append(buffer)
            let total = recorder.sampleCount
            if total > cursor {
                session.append(samples: recorder.samples(in: cursor..<total))
                cursor = total
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        let released = Date()
        _ = recorder.stop()
        // Pad 200 ms of trailing silence so server VAD flushes the final syllable cleanly.
        session.append(samples: [Float](repeating: 0, count: 3_200))
        let raw = try await session.finish(timeoutSeconds: 10)
        var text = TranscriptCleaner.clean(raw, localeIdentifier: localeIdentifier, vocabulary: vocabulary, lowercaseCapitals: false)
        if localeIdentifier == "zh-CN" {
            text = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        }
        if !text.isEmpty, let chunkProcessor {
            text = await chunkProcessor(text, true)
        }
        text = Self.endingSentence(text, localeIdentifier: localeIdentifier)
        return (text, Date().timeIntervalSince(released))
    }

    override func transcribeSamples(_ samples: [Float], previousText: String) async throws -> String {
        guard let key = AI.key(for: .qwen) else { throw QwenCloudASRError.missingKey }
        let locale = localeIdentifier
        let vocab = vocabulary
        let model = modelOverride ?? DashScopeConfig.asrModel
        let region = DashScopeConfig.region
        let compatibleEndpoint = DashScopeConfig.chatCompletionsURL
        let nativeEndpoint = DashScopeConfig.nativeMultimodalURL
        let language = Self.languageCode(for: locale)
        let context = Self.buildContext(vocabulary: vocab, previousText: previousText)

        let raw: String = try await Task.detached(priority: .userInitiated) {
            let wav = Self.encodeWAV(samples: samples, sampleRate: 16_000)
            let dataURI = "data:audio/wav;base64," + wav.base64EncodedString()

            if region != .custom {
                let request = try Self.buildNativeRequest(
                    url: nativeEndpoint,
                    key: key,
                    model: model,
                    dataURI: dataURI,
                    context: context,
                    language: language
                )
                return try await Self.sendWithRetry(request, model: model)
            }

            let request = try Self.buildCompatibleRequest(
                url: compatibleEndpoint,
                key: key,
                model: model,
                dataURI: dataURI,
                context: context,
                language: language
            )
            do {
                return try await Self.sendWithRetry(request, model: model)
            } catch let QwenCloudASRError.http(code, message, _)
                where (code == 400 || code == 404) && (message?.lowercased().contains("compatibility mode") == true) {
                let nativeRequest = try Self.buildNativeRequest(
                    url: nativeEndpoint,
                    key: key,
                    model: model,
                    dataURI: dataURI,
                    context: context,
                    language: language
                )
                return try await Self.sendWithRetry(nativeRequest, model: model)
            }
        }.value

        if raw.isEmpty { return "" }
        var text = TranscriptCleaner.clean(raw, localeIdentifier: locale, vocabulary: vocab, lowercaseCapitals: false)
        if locale == "zh-CN" {
            text = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        }
        return text
    }

    nonisolated private static func buildCompatibleRequest(
        url: URL,
        key: String,
        model: String,
        dataURI: String,
        context: String,
        language: String?
    ) throws -> URLRequest {
        var messages: [[String: Any]] = []
        if !context.isEmpty {
            messages.append([
                "role": "system",
                "content": [["type": "text", "text": context]],
            ])
        }
        messages.append([
            "role": "user",
            "content": [[
                "type": "input_audio",
                "input_audio": ["data": dataURI],
            ]],
        ])
        var asrOptions: [String: Any] = ["enable_itn": true]
        if let language { asrOptions["language"] = language }

        let body: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": false,
            "asr_options": asrOptions,
        ]
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    nonisolated private static func buildNativeRequest(
        url: URL,
        key: String,
        model: String,
        dataURI: String,
        context: String,
        language: String?
    ) throws -> URLRequest {
        var messages: [[String: Any]] = []
        if !context.isEmpty {
            messages.append([
                "role": "system",
                "content": [["text": context]],
            ])
        }
        messages.append([
            "role": "user",
            "content": [["audio": dataURI]],
        ])
        var asrOptions: [String: Any] = ["enable_itn": true]
        if let language { asrOptions["language"] = language }

        let body: [String: Any] = [
            "model": model,
            "input": ["messages": messages],
            "parameters": [
                "format": "wav",
                "sample_rate": 16_000,
                "asr_options": asrOptions,
                "result_format": "message",
            ],
        ]
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("disable", forHTTPHeaderField: "X-DashScope-SSE")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Retries once on transient network glitches, rate limits (429), or server 5xx errors.
    nonisolated private static func sendWithRetry(_ request: URLRequest, model: String) async throws -> String {
        do {
            return try await sendOnce(request, model: model)
        } catch let error as QwenCloudASRError where isTransient(error) {
            try await Task.sleep(for: .milliseconds(400))
            return try await sendOnce(request, model: model)
        }
    }

    nonisolated private static func isTransient(_ error: QwenCloudASRError) -> Bool {
        switch error {
        case .network: return true
        case .http(let code, _, _): return code == 429 || (500...599).contains(code)
        case .missingKey, .unusableResult: return false
        }
    }

    nonisolated private static func sendOnce(_ request: URLRequest, model: String) async throws -> String {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await withTimeout(seconds: 30) { [request] in
                try await URLSession.shared.data(for: request)
            }
        } catch SpeechEngineError.timeout {
            throw QwenCloudASRError.network(L("30 秒内没有回应", "no reply within 30 s"))
        } catch {
            throw QwenCloudASRError.network(error.localizedDescription)
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw QwenCloudASRError.http(status, AI.errorMessage(in: data), model: model)
        }
        return try extractTranscript(from: data)
    }

    /// Runs an end-to-end ASR test against `modelID` using the bundled benchmark clip (or a short silent clip if unavailable).
    static func testModel(_ modelID: String) async throws -> (text: String, seconds: Double) {
        let engine = QwenCloudASREngine()
        engine.localeIdentifier = Settings.shared.localeIdentifier
        engine.modelOverride = modelID
        let started = Date()
        let text: String
        if let url = Bundle.main.url(forResource: "benchmark", withExtension: "m4a") {
            text = try await engine.transcribe(fileAt: url, vocabulary: Vocabulary.terms(in: Settings.shared.vocabulary))
        } else {
            let silentSamples = [Float](repeating: 0, count: 8_000)
            text = try await engine.transcribeSamples(silentSamples, previousText: "")
        }
        return (text, Date().timeIntervalSince(started))
    }

    /// Runs an end-to-end ASR test using the currently selected ASR model.
    static func testConnection() async throws -> String {
        try await testModel(DashScopeConfig.asrModel).text
    }

    nonisolated static func languageCode(for localeIdentifier: String) -> String? {
        switch localeIdentifier {
        case "zh-HK": return "yue"
        case "zh-CN", "zh-TW": return "zh"
        default:
            if localeIdentifier.hasPrefix("en") { return "en" }
            if localeIdentifier.hasPrefix("ja") { return "ja" }
            if localeIdentifier.hasPrefix("ko") { return "ko" }
            return nil
        }
    }

    nonisolated private static func buildContext(vocabulary: [String], previousText: String) -> String {
        var seen = Set<String>()
        let terms = vocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        var parts: [String] = []
        if !terms.isEmpty {
            parts.append(terms.joined(separator: "、"))
        }
        let trimmedPrevious = previousText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrevious.isEmpty {
            parts.append(String(trimmedPrevious.suffix(80)))
        }
        return parts.joined(separator: "\n")
    }

    nonisolated static func extractTranscript(from data: Data) throws -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw QwenCloudASRError.unusableResult
        }
        if let choices = json["choices"] as? [[String: Any]],
           let message = choices.first?["message"] as? [String: Any],
           let text = extractContent(from: message) {
            return text
        }
        if let output = json["output"] as? [String: Any] {
            if let choices = output["choices"] as? [[String: Any]],
               let message = choices.first?["message"] as? [String: Any],
               let text = extractContent(from: message) {
                return text
            }
            if let text = output["text"] as? String {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        throw QwenCloudASRError.unusableResult
    }

    nonisolated private static func extractContent(from message: [String: Any]) -> String? {
        if let content = message["content"] as? String {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let parts = message["content"] as? [[String: Any]] {
            let joined = parts.compactMap { $0["text"] as? String }.joined()
            return joined.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// Encodes 16 kHz mono float samples into little-endian 16-bit signed PCM.
    nonisolated static func encodePCM16(samples: [Float]) -> Data {
        var data = Data()
        data.reserveCapacity(samples.count * 2)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            var le = Int16((clamped * 32767.0).rounded()).littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Encodes 16 kHz mono float samples into a standard 44-byte RIFF/WAVE 16-bit PCM file.
    nonisolated static func encodeWAV(samples: [Float], sampleRate: Int = 16_000) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)
        let dataSize = UInt32(samples.count * Int(blockAlign))
        let riffSize = 36 + dataSize

        var data = Data()
        data.reserveCapacity(44 + Int(dataSize))

        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: "RIFF".utf8)
        appendLE(riffSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16))           // PCM subchunk size
        appendLE(UInt16(1))            // AudioFormat = 1 (PCM)
        appendLE(numChannels)
        appendLE(UInt32(sampleRate))
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize)
        data.append(encodePCM16(samples: samples))
        return data
    }
}
