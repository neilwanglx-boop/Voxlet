import AVFoundation

enum SpeechEngineError: LocalizedError {
    case noAudioFormat
    case microphoneUnavailable
    case notReady
    case timeout

    var errorDescription: String? {
        switch self {
        case .noAudioFormat: return L("无法获取语音模型的音频格式", "Couldn't get the speech model's audio format")
        case .microphoneUnavailable: return L("没有可用的麦克风，或未允许麦克风权限", "No microphone available, or microphone access isn't allowed")
        case .notReady: return L("语音模型还没准备好", "The speech model isn't ready yet")
        case .timeout: return L("处理超时", "Timed out")
        }
    }
}

/// What the dictation flow needs from a recogniser; implemented by `LocalSpeechEngine` subclasses.
@MainActor
protocol DictationEngine: AnyObject {
    var isReady: Bool { get }
    func start(
        vocabulary: [String],
        onPartial: @escaping @MainActor (String) -> Void,
        onLevel: @escaping @Sendable (Float) -> Void
    ) throws
    func finish() async throws -> String
    func cancel()
}

/// Converts microphone buffers (e.g. 48 kHz stereo float) into the format the engine wants.
final class BufferConverter: @unchecked Sendable {
    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format || converter?.outputFormat != format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
        }
        guard let converter else { throw SpeechEngineError.noAudioFormat }

        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw SpeechEngineError.noAudioFormat
        }
        var error: NSError?
        var consumed = false
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        if status == .error { throw error ?? SpeechEngineError.noAudioFormat }
        return output
    }
}

enum AudioLevel {
    /// RMS level mapped from -50 dB…0 dB to 0…1 for the waveform.
    static func normalized(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += samples[i] * samples[i] }
        let rms = (sum / Float(count)).squareRoot()
        let decibels = 20 * log10(max(rms, 1e-6))
        return max(0, min(1, (decibels + 50) / 50))
    }
}

func withTimeout<T: Sendable>(seconds: Double, _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw SpeechEngineError.timeout
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw SpeechEngineError.timeout }
        return result
    }
}
