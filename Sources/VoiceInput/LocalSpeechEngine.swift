import AudioToolbox
import AVFoundation

/// A temporary aid for "the first words go missing". With `defaults write local.voiceinput.app diagnostics -bool true`
/// (and a relaunch), each dictation saves its recording (the last five are kept) and logs how long the microphone took to
/// deliver audio and how loud the first moments were, in ~/Library/Application Support/VoiceInput/Diagnostics.
enum Diagnostics {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "diagnostics") }

    static let folder = ModelStore.directory.deletingLastPathComponent().appendingPathComponent("Diagnostics", isDirectory: true)

    /// One line in the log, e.g. what happened on a key press.
    static func note(_ message: String) {
        guard isOn else { return }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).dateTimeSeparator(.space))
        append("\(stamp)  \(message)\n")
    }

    private static func append(_ line: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appendingPathComponent("diagnostics.log")
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: log, atomically: true, encoding: .utf8)
        }
    }

    static func record(_ samples: [Float], startupDelay: TimeInterval?, engine: String, text: String) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).dateTimeSeparator(.space))
            .replacingOccurrences(of: ":", with: ".")
        let wav = folder.appendingPathComponent("recording \(stamp).wav")
        if let buffer = AVAudioPCMBuffer(pcmFormat: PCMRecorder.format, frameCapacity: AVAudioFrameCount(max(1, samples.count))) {
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
            if let file = try? AVAudioFile(forWriting: wav, settings: PCMRecorder.format.settings) {
                try? file.write(from: buffer)
                if #available(macOS 15.0, *) {
                    file.close()
                }
            }
        }
        let recordings = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "wav" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for old in recordings.dropLast(5) { try? FileManager.default.removeItem(at: old) }

        // Loudness of the first 0.3 s in 50 ms steps: speech already loud in the first step means it began before recording.
        let opening = stride(from: 0, to: min(samples.count, 4_800), by: 800).map { start in
            String(format: "%.3f", LocalSpeechEngine.rms(Array(samples[start..<min(samples.count, start + 800)])))
        }
        let delay = startupDelay.map { String(format: "%.0f ms", $0 * 1000) } ?? "-"
        append("\(stamp)  \(engine)  mic delay \(delay)  length \(String(format: "%.1f", Double(samples.count) / 16_000)) s  opening RMS \(opening.joined(separator: " "))  text: \(text.prefix(40))\n")
    }
}

enum ProcessMemory {
    /// This process's memory footprint in bytes (what Activity Monitor shows as Memory).
    static func footprint() -> Int64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int64(info.phys_footprint) : nil
    }
}

/// The microphone, read with an input-only AudioQueue. AVAudioEngine records through a device it builds from the
/// default input and output together, and that delivered about 0.5–1.2 s of pure zeros after starting (with both the
/// Bluetooth and the USB microphone on the user's Mac), swallowing the first words. The queue reads the input device
/// directly and converts to 16 kHz mono itself; a new one is made for each dictation, so it always uses the current
/// default input.
final class Microphone: @unchecked Sendable {
    static let shared = Microphone()
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private let lock = NSLock()
    private var queue: AudioQueueRef?
    private var tap: AVAudioNodeTapBlock?

    /// Starts delivering microphone buffers to `tap` (on the queue's own thread).
    func start(tap: @escaping AVAudioNodeTapBlock) throws {
        stop()
        var description = Self.format.streamDescription.pointee
        var newQueue: AudioQueueRef?
        let status = AudioQueueNewInput(&description, Self.callback, Unmanaged.passUnretained(self).toOpaque(), nil, nil, 0, &newQueue)
        guard status == noErr, let newQueue else { throw SpeechEngineError.microphoneUnavailable }
        let preferredUID = UserDefaults.standard.string(forKey: "inputDeviceUID")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !preferredUID.isEmpty {
            var deviceUID = Unmanaged.passUnretained(preferredUID as CFString)
            _ = AudioQueueSetProperty(newQueue, kAudioQueueProperty_CurrentDevice, &deviceUID, UInt32(MemoryLayout<Unmanaged<CFString>>.size))
        }
        // Three 50 ms buffers keep audio flowing while one is being handed on.
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            guard AudioQueueAllocateBuffer(newQueue, 800 * 4, &buffer) == noErr, let buffer else { continue }
            AudioQueueEnqueueBuffer(newQueue, buffer, 0, nil)
        }
        lock.withLock {
            self.tap = tap
            queue = newQueue
        }
        guard AudioQueueStart(newQueue, nil) == noErr else {
            stop()
            throw SpeechEngineError.microphoneUnavailable
        }
    }

    /// Stopping waits for the queue's callback, which takes `lock`, so the queue is stopped outside it.
    func stop() {
        let finished = lock.withLock { () -> AudioQueueRef? in
            defer {
                queue = nil
                tap = nil
            }
            return queue
        }
        guard let finished else { return }
        AudioQueueStop(finished, true)
        AudioQueueDispose(finished, true)
    }

    private static let callback: AudioQueueInputCallback = { userData, queue, buffer, _, _, _ in
        guard let userData else { return }
        let microphone = Unmanaged<Microphone>.fromOpaque(userData).takeUnretainedValue()
        let frames = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Float>.size
        if frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) {
            pcm.frameLength = AVAudioFrameCount(frames)
            memcpy(pcm.floatChannelData![0], buffer.pointee.mAudioData, frames * MemoryLayout<Float>.size)
            let tap = microphone.lock.withLock { microphone.queue == queue ? microphone.tap : nil }
            tap?(pcm, AVAudioTime(hostTime: mach_absolute_time()))
        }
        AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
    }
}

/// Records the microphone as 16 kHz mono float samples, the format the local models expect.
final class PCMRecorder: @unchecked Sendable {
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!

    private let converter = BufferConverter()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var recording = false
    private var startedAt = Date()
    private var firstBufferAt: Date?

    func start(onLevel: @escaping @Sendable (Float) -> Void) throws {
        startedAt = Date()
        try Microphone.shared.start(tap: Self.tapBlock(feeding: self, onLevel: onLevel))
        recording = true
    }

    /// Seconds from `start` to the first microphone buffer: speech before that isn't recorded.
    var startupDelay: TimeInterval? {
        lock.withLock { firstBufferAt.map { $0.timeIntervalSince(startedAt) } }
    }

    /// Built outside any actor so the closure is safe to run on the realtime audio thread.
    private static func tapBlock(feeding recorder: PCMRecorder, onLevel: @escaping @Sendable (Float) -> Void) -> AVAudioNodeTapBlock {
        return { buffer, _ in
            onLevel(AudioLevel.normalized(buffer))
            recorder.append(buffer)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converted = try? converter.convert(buffer, to: Self.format),
              let channel = converted.floatChannelData?[0] else { return }
        let chunk = UnsafeBufferPointer(start: channel, count: Int(converted.frameLength))
        lock.withLock {
            if firstBufferAt == nil { firstBufferAt = Date() }
            samples.append(contentsOf: chunk)
        }
    }

    var sampleCount: Int {
        lock.withLock { samples.count }
    }

    func samples(in range: Range<Int>) -> [Float] {
        lock.withLock { Array(samples[range.clamped(to: 0..<samples.count)]) }
    }

    /// Stops recording and returns everything captured.
    func stop() -> [Float] {
        if recording {
            Microphone.shared.stop()
            recording = false
        }
        return lock.withLock { samples }
    }
}

/// Shared machinery for engines that record 16 kHz audio and run a model on this Mac (Whisper, SenseVoice).
/// Short dictation is transcribed in one pass after release. Long dictation is cut at pauses and transcribed in the
/// background while you keep talking, so the wait after release stays short.
/// Subclasses provide `isReady` and `transcribeSamples`.
@MainActor
class LocalSpeechEngine: DictationEngine {
    var localeIdentifier = "zh-CN"
    /// Applied to each piece of text as soon as it's transcribed (e.g. clean-up plus AI proofreading), in parallel with
    /// recording; `finish()` then returns already-processed text. Set it before `start`.
    /// The second argument says whether this is the last piece of the dictation.
    var chunkProcessor: (@Sendable (String, Bool) async -> String)?
    /// Called with brief processing status messages (e.g. "AI proofreading…") for the floating pill.
    var onStatus: (@MainActor (String) -> Void)?
    /// How many separately transcribed pieces the last finished dictation was made of.
    private(set) var lastPieceCount = 0
    /// Full 16 kHz mono recording from the most recent finished dictation (used for retry / fallback).
    private(set) var lastRecordedSamples: [Float] = []
    /// The user's terms for the current dictation.
    private(set) var vocabulary: [String] = []

    private var recorder: PCMRecorder?
    var chunkThresholdSeconds: Int { chunkProcessor == nil ? 25 : 12 }
    var minimumChunkSeconds: Int { chunkProcessor == nil ? 20 : 8 }
    var allowsBackgroundChunking: Bool { true }

    /// A Whisper pass costs about the same for anything up to 30 s, so only speech beyond this is worth splitting off
    /// early. With a slow per-chunk step (AI proofreading) chunks are cut sooner, so the piece left at release is short.
    /// Models with an input limit get pieces that stay safely below it.
    private var chunkThreshold: Int {
        let preferred = chunkThresholdSeconds * 16_000
        guard let limit = maximumInputSamples else { return preferred }
        return min(preferred, limit - 2 * 16_000)
    }
    /// Background chunks are at least this long, so the pause search never produces tiny pieces.
    private var minimumChunk: Int {
        let preferred = minimumChunkSeconds * 16_000
        guard maximumInputSamples != nil else { return preferred }
        return min(preferred, chunkThreshold * 2 / 3)
    }
    /// Samples already handed to background transcription.
    private var committed = 0
    /// Raw transcripts of background chunks (used as model context and for the live preview).
    private var chunkTexts: [String] = []
    /// The same chunks after `chunkProcessor`, running in parallel.
    private var processedChunks: [Task<String, Never>] = []
    /// First error encountered by a background chunk, surfaced on `finish()` instead of silently dropping audio.
    private var chunkError: Error?
    /// Tail of the chain of background chunk transcriptions; each waits for the one before it.
    private var chunkTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var onPartial: (@MainActor (String) -> Void)?
    /// Bumped on every start and cancel, so results from an abandoned dictation are ignored.
    private var session = 0

    var activeSampleCount: Int { recorder?.sampleCount ?? 0 }

    func activeSamples(in range: Range<Int>) -> [Float] {
        recorder?.samples(in: range) ?? []
    }

    func stopActiveRecorder() -> (samples: [Float], startupDelay: TimeInterval?) {
        monitorTask?.cancel()
        monitorTask = nil
        guard let recorder else { return ([], nil) }
        self.recorder = nil
        let samples = recorder.stop()
        lastRecordedSamples = samples
        return (samples, recorder.startupDelay)
    }

    func setLastPieceCount(_ count: Int) {
        lastPieceCount = count
    }

    func recordDiagnosticsIfEnabled(_ samples: [Float], startupDelay: TimeInterval?, text: String) {
        guard Diagnostics.isOn else { return }
        let engine = String(describing: type(of: self))
        Task.detached(priority: .utility) { Diagnostics.record(samples, startupDelay: startupDelay, engine: engine, text: text) }
    }

    func resetSession() {
        reset()
    }

    // MARK: - Provided by each model

    var isReady: Bool { false }

    /// Longest audio the model handles in one pass, in samples (nil: no limit). Longer pieces are split at a pause first.
    var maximumInputSamples: Int? { nil }

    /// Recreates the loaded model, giving back the working memory decoding left behind (ONNX Runtime keeps it).
    func reload() async throws {}

    /// Transcribes one stretch of speech; `previousText` is what came just before it, for context.
    func transcribeSamples(_ samples: [Float], previousText: String) async throws -> String {
        preconditionFailure("\(type(of: self)) must implement transcribeSamples")
    }

    // MARK: - Dictation

    func start(
        vocabulary: [String],
        onPartial: @escaping @MainActor (String) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws {
        guard isReady else { throw SpeechEngineError.notReady }
        cancel()
        let recorder = PCMRecorder()
        try recorder.start(onLevel: onLevel)
        begin(recorder, vocabulary: vocabulary, onPartial: onPartial)
    }

    func finish() async throws -> String {
        guard let recorder, isReady else { return "" }
        self.recorder = nil
        monitorTask?.cancel()
        monitorTask = nil
        let samples = recorder.stop()
        lastRecordedSamples = samples
        let startupDelay = recorder.startupDelay
        let remainder = committed < samples.count ? Array(samples[committed...]) : []
        // Earlier chunks finish first, so the last piece can use their text as context.
        await chunkTask?.value
        if let chunkError {
            reset()
            throw chunkError
        }
        let tail: String
        do {
            tail = try await transcribe(remainder, previousText: joined(chunkTexts))
        } catch {
            reset()
            throw error
        }
        var parts: [String] = []
        for chunk in processedChunks {
            parts.append(await chunk.value)
        }
        if !tail.isEmpty {
            if let chunkProcessor {
                onStatus?(L("正在 AI 校对…", "AI proofreading…"))
                parts.append(await chunkProcessor(tail, true))
            } else {
                parts.append(tail)
            }
        }
        lastPieceCount = parts.filter { !$0.isEmpty }.count
        let text = Self.endingSentence(joinedPieces(parts), localeIdentifier: localeIdentifier)
        recordDiagnosticsIfEnabled(samples, startupDelay: startupDelay, text: text)
        reset()
        return text
    }

    func transcribeSavedSamples(_ samples: [Float], vocabulary: [String] = []) async throws -> String {
        guard isReady else { throw SpeechEngineError.notReady }
        self.vocabulary = vocabulary
        lastRecordedSamples = samples
        var text = try await transcribe(samples, previousText: "")
        if !text.isEmpty, let chunkProcessor {
            onStatus?(L("正在 AI 校对…", "AI proofreading…"))
            text = await chunkProcessor(text, true)
        }
        lastPieceCount = text.isEmpty ? 0 : 1
        return Self.endingSentence(text, localeIdentifier: localeIdentifier)
    }

    func cancel() {
        session += 1
        _ = recorder?.stop()
        recorder = nil
        reset()
    }

    /// Plays a file into the engine at real speed, as if it were being spoken, and reports the wait after "release".
    func simulateDictation(
        fileAt url: URL,
        vocabulary: [String] = [],
        onPartial: @escaping @MainActor (String) -> Void = { _ in }
    ) async throws -> (text: String, waitAfterRelease: TimeInterval) {
        guard isReady else { throw SpeechEngineError.notReady }
        cancel()
        let file = try AVAudioFile(forReading: url)
        let recorder = PCMRecorder()
        begin(recorder, vocabulary: vocabulary, onPartial: onPartial)
        let step = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: step) else { break }
            try file.read(into: buffer, frameCount: step)
            if buffer.frameLength == 0 { break }
            recorder.append(buffer)
            try await Task.sleep(for: .milliseconds(100))
        }
        let released = Date()
        let text = try await finish()
        return (text, Date().timeIntervalSince(released))
    }

    /// Runs a whole audio file in one pass (used by the command-line test).
    func transcribe(fileAt url: URL, vocabulary: [String] = []) async throws -> String {
        guard isReady else { throw SpeechEngineError.notReady }
        let file = try AVAudioFile(forReading: url)
        let recorder = PCMRecorder()
        let chunk: AVAudioFrameCount = 16_384
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { break }
            try file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength == 0 { break }
            recorder.append(buffer)
        }
        self.vocabulary = vocabulary
        return Self.endingSentence(try await transcribe(recorder.stop(), previousText: ""), localeIdentifier: localeIdentifier)
    }

    private func transcribe(_ samples: [Float], previousText: String) async throws -> String {
        let trimmed = Self.trimSilence(samples)
        // Too short or silent: models tend to invent text ("谢谢观看") rather than return nothing.
        guard trimmed.count > 16_000 * 3 / 10, Self.rms(trimmed) > 0.003 else { return "" }
        if let limit = maximumInputSamples, trimmed.count > limit {
            let cut = Self.splitPoint(in: trimmed, limit: limit)
            // A forced split is mid-thought more often than not: don't let it end a sentence.
            let head = Self.softenEnd(try await transcribe(Array(trimmed[..<cut]), previousText: previousText))
            let tail = try await transcribe(Array(trimmed[cut...]), previousText: joined([previousText, head].filter { !$0.isEmpty }))
            return joinedPieces([head, tail])
        }
        return try await transcribeSamples(trimmed, previousText: previousText)
    }

    /// Trims leading and trailing silence on longer recordings (> 5 s), keeping a 0.40 s margin so soft trailing syllables stay intact.
    nonisolated static func trimSilence(_ samples: [Float], sampleRate: Int = 16_000) -> [Float] {
        guard !samples.isEmpty else { return [] }
        if samples.count <= sampleRate * 5 {
            return samples
        }
        let frame = max(1, sampleRate / 20)
        let threshold: Float = 0.0012
        var firstVoice: Int?
        var lastVoice: Int?
        var index = 0
        while index < samples.count {
            let end = min(samples.count, index + frame)
            if rms(Array(samples[index..<end])) > threshold {
                if firstVoice == nil { firstVoice = index }
                lastVoice = end
            }
            index = end
        }
        guard let firstVoice, let lastVoice else { return [] }
        let margin = sampleRate * 40 / 100
        let start = max(0, firstVoice - margin)
        let end = min(samples.count, lastVoice + margin)
        return Array(samples[start..<end])
    }

    private func begin(_ recorder: PCMRecorder, vocabulary: [String], onPartial: @escaping @MainActor (String) -> Void) {
        reset()
        self.recorder = recorder
        self.vocabulary = vocabulary
        self.onPartial = onPartial
        let current = session
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, self.session == current else { return }
                self.splitOffChunkIfReady()
            }
        }
    }

    private func reset() {
        monitorTask?.cancel()
        monitorTask = nil
        chunkTask = nil
        chunkTexts = []
        processedChunks = []
        chunkError = nil
        committed = 0
        onPartial = nil
    }

    /// Once enough unprocessed speech has built up, cut it at the latest pause and transcribe that part in the background.
    private func splitOffChunkIfReady() {
        guard allowsBackgroundChunking, let recorder, isReady else { return }
        let total = recorder.sampleCount
        guard total - committed >= chunkThreshold else { return }
        // Leave the last half second alone: a word may still be in progress there.
        let searchStart = committed + minimumChunk
        let searchEnd = total - 8_000
        guard searchEnd > searchStart,
              let pause = Self.lastPauseWithLength(in: recorder.samples(in: searchStart..<searchEnd)) else { return }
        let cut = searchStart + pause.offset
        // Decoded without what follows, a piece ends in "。" whatever was said. Sentence ends pause longer than commas
        // (≈1 s against ≈0.5 s in the Windows test recordings), so after a short pause the sentence carries on.
        let continues = pause.milliseconds < Self.sentenceEndPause
        let chunk = recorder.samples(in: committed..<cut)
        committed = cut
        let previous = chunkTask
        let current = session
        chunkTask = Task { [weak self] in
            await previous?.value
            guard let self, self.session == current else { return }
            do {
                let raw = try await self.transcribe(chunk, previousText: self.joined(self.chunkTexts))
                let text = continues ? Self.softenEnd(raw) : raw
                guard self.session == current else { return }
                if !text.isEmpty {
                    self.chunkTexts.append(text)
                    // Process in parallel, so a slow step like proofreading never holds up the next transcription.
                    let processor = self.chunkProcessor
                    self.processedChunks.append(Task { await processor?(text, false) ?? text })
                }
                self.onPartial?(self.joinedPieces(self.chunkTexts))
            } catch {
                guard self.session == current else { return }
                if self.chunkError == nil { self.chunkError = error }
            }
        }
    }

    private func joined(_ parts: [String]) -> String {
        parts.joined(separator: localeIdentifier.hasPrefix("zh") ? "" : " ")
    }

    /// Joins separately transcribed pieces into the final text. Models end every piece with a full stop, but a piece
    /// is cut at a pause, often mid-sentence ("…重点有三个，第一。" + "把支付流程…"); a full stop after a short
    /// fragment like that becomes a comma.
    private func joinedPieces(_ parts: [String]) -> String {
        let pieces = parts.filter { !$0.isEmpty }
        guard localeIdentifier.hasPrefix("zh") else { return joined(pieces) }
        return pieces.enumerated().map { index, piece in
            index < pieces.count - 1 ? Self.continuingSentence(piece) : piece
        }.joined()
    }

    nonisolated static func continuingSentence(_ piece: String) -> String {
        guard piece.hasSuffix("。") else { return piece }
        let body = piece.dropLast()
        let lastClause = body.split(whereSeparator: { "。！？，；：".contains($0) }).last ?? body[...]
        return lastClause.count <= 4 ? body + "，" : piece
    }

    /// Models often stop on a comma when the speaker trails off; end Chinese dictation with a full stop instead.
    nonisolated static func endingSentence(_ text: String, localeIdentifier: String) -> String {
        guard localeIdentifier.hasPrefix("zh"), let last = text.last, "，、,".contains(last) else { return text }
        return String(text.dropLast()) + "。"
    }

    /// Where to cut audio that is longer than `limit`: the latest pause in the second half of the allowed length,
    /// otherwise the quietest tenth of a second there.
    nonisolated static func splitPoint(in samples: [Float], limit: Int) -> Int {
        let start = limit / 2
        let end = min(limit, samples.count)
        if let pause = lastPause(in: Array(samples[start..<end])) { return start + pause }
        let frame = 1_600
        var best = end
        var quietest = Float.greatestFiniteMagnitude
        var position = start
        while position + frame <= end {
            let level = rms(Array(samples[position ..< position + frame]))
            if level < quietest {
                quietest = level
                best = position + frame / 2
            }
            position += frame
        }
        return best
    }

    /// A pause at least this long (ms) at a cut counts as the end of a sentence.
    nonisolated static let sentenceEndPause = 700

    /// Turns a closing "。" into "，"; other endings (？！, English) are kept.
    nonisolated static func softenEnd(_ text: String) -> String {
        text.hasSuffix("。") ? String(text.dropLast()) + "，" : text
    }

    /// Sample offset of the middle of the last stretch (≥ 0.3 s) that is clearly quieter than the speech around it.
    nonisolated static func lastPause(in samples: [Float]) -> Int? {
        lastPauseWithLength(in: samples)?.offset
    }

    /// The last pause, as in `lastPause`, with how long it lasts.
    nonisolated static func lastPauseWithLength(in samples: [Float]) -> (offset: Int, milliseconds: Int)? {
        let frame = 1_600
        let frameCount = samples.count / frame
        guard frameCount >= 3 else { return nil }
        let levels = (0..<frameCount).map { rms(Array(samples[$0 * frame ..< ($0 + 1) * frame])) }
        let sorted = levels.sorted()
        // Quiet means well above the noise floor is ruled out, and well below typical speech.
        let threshold = min(max(sorted[frameCount / 10] * 2, 0.004), sorted[frameCount / 2] * 0.5)
        var last: (center: Int, frames: Int)?
        var runStart: Int?
        for index in 0...frameCount {
            if index < frameCount, levels[index] <= threshold {
                if runStart == nil { runStart = index }
            } else if let start = runStart {
                if index - start >= 3 { last = ((start + index) / 2, index - start) }
                runStart = nil
            }
        }
        // Frames are 0.1 s long.
        return last.map { ($0.center * frame, $0.frames * 100) }
    }

    nonisolated static func rms(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        return (sum / Float(samples.count)).squareRoot()
    }
}
