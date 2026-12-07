import Foundation
import whisper

enum WhisperModel: String, CaseIterable, Identifiable {
    case turbo
    case turboHigh
    case small

    var id: String { rawValue }

    var title: String {
        switch self {
        case .turbo: return L("Large v3 Turbo（推荐）", "Large v3 Turbo (recommended)")
        case .turboHigh: return L("Large v3 Turbo 高精度", "Large v3 Turbo, high precision")
        case .small: return L("Small 轻量版", "Small (light)")
        }
    }

    var detail: String {
        switch self {
        case .turbo: return L("准确率和速度最均衡，中英混说效果好", "Best balance of accuracy and speed; good with mixed Chinese and English")
        case .turboHigh: return L("比推荐版略准，更占空间和内存", "Slightly more accurate; more disk space and memory")
        case .small: return L("最快最省空间，中文准确率较低", "Fastest and smallest; less accurate on Chinese")
        }
    }

    var fileName: String {
        switch self {
        case .turbo: return "ggml-large-v3-turbo-q5_0.bin"
        case .turboHigh: return "ggml-large-v3-turbo-q8_0.bin"
        case .small: return "ggml-small-q5_1.bin"
        }
    }

    private var fileBytes: Int64 {
        switch self {
        case .turbo: return 574_041_195
        case .turboHigh: return 874_188_075
        case .small: return 190_085_487
        }
    }

    /// SHA-256 published by Hugging Face for the file.
    private var sha256: String {
        switch self {
        case .turbo: return "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
        case .turboHigh: return "317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1"
        case .small: return "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
        }
    }

    var localURL: URL {
        directory.appendingPathComponent(fileName)
    }
}

extension WhisperModel: DownloadableModel {
    var storageID: String { "whisper-\(rawValue)" }
    var directory: URL { ModelStore.directory }

    var files: [ModelFile] {
        let url = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/\(fileName)")!
        return [ModelFile(name: fileName, urls: [url], sha256: sha256, byteCount: fileBytes)]
    }
}

enum WhisperError: LocalizedError {
    case modelMissing
    case loadFailed

    var errorDescription: String? {
        switch self {
        case .modelMissing: return L("还没有下载 Whisper 模型", "The Whisper model isn't downloaded yet")
        case .loadFailed: return L("Whisper 模型加载失败", "Couldn't load the Whisper model")
        }
    }
}

/// A loaded whisper.cpp model. whisper_full isn't thread-safe per context, so calls are serialised.
final class WhisperContext: @unchecked Sendable {
    private let pointer: OpaquePointer
    private let lock = NSLock()
    /// Set VOICEINPUT_WHISPER_LOG=1 to see whisper.cpp's own log and per-stage timings on stderr.
    private static let debugLogging = ProcessInfo.processInfo.environment["VOICEINPUT_WHISPER_LOG"] != nil

    init(modelPath: String) throws {
        if !Self.debugLogging { whisper_log_set({ _, _, _ in }, nil) }
        var params = whisper_context_default_params()
        params.use_gpu = true
        params.flash_attn = true
        guard let context = whisper_init_from_file_with_params(modelPath, params) else {
            throw WhisperError.loadFailed
        }
        pointer = context
    }

    deinit {
        whisper_free(pointer)
    }

    /// `beamSize` 1 is greedy decoding: faster; larger beams can be slightly more accurate.
    /// The encoder always gets the full 30 s window: shrinking `audio_ctx` made Large v3 Turbo garble Chinese.
    func transcribe(_ samples: [Float], language: String, prompt: String, beamSize: Int = 5) -> String {
        lock.lock()
        defer { lock.unlock() }
        var params = whisper_full_default_params(beamSize > 1 ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY)
        params.n_threads = Int32(max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        params.beam_search.beam_size = Int32(beamSize)
        params.translate = false
        params.no_context = true
        params.no_timestamps = true
        params.single_segment = false
        params.print_special = false
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.suppress_blank = true
        params.detect_language = false

        return language.withCString { languagePointer in
            prompt.withCString { promptPointer in
                params.language = languagePointer
                params.initial_prompt = prompt.isEmpty ? nil : promptPointer
                if Self.debugLogging { whisper_reset_timings(pointer) }
                let status = samples.withUnsafeBufferPointer { buffer in
                    whisper_full(pointer, params, buffer.baseAddress, Int32(buffer.count))
                }
                if Self.debugLogging { whisper_print_timings(pointer) }
                guard status == 0 else { return "" }
                var text = ""
                for index in 0..<whisper_full_n_segments(pointer) {
                    if let segment = whisper_full_get_segment_text(pointer, index) {
                        text += String(cString: segment)
                    }
                }
                return text
            }
        }
    }
}

/// Offline Whisper engine (recording and long-dictation chunking come from `LocalSpeechEngine`).
@MainActor
final class WhisperEngine: LocalSpeechEngine {
    private(set) var loadedModel: WhisperModel?
    private var context: WhisperContext?
    var beamSize = 5

    override var isReady: Bool { context != nil }

    func load(_ model: WhisperModel) async throws {
        if loadedModel == model, context != nil { return }
        guard model.isDownloaded else { throw WhisperError.modelMissing }
        unload()
        let path = model.localURL.path
        let context = try await Task.detached(priority: .userInitiated) {
            let context = try WhisperContext(modelPath: path)
            // Compile the GPU kernels now so the first dictation isn't slow.
            _ = context.transcribe([Float](repeating: 0, count: 16_000), language: "en", prompt: "")
            return context
        }.value
        self.context = context
        loadedModel = model
    }

    func unload() {
        cancel()
        context = nil
        loadedModel = nil
    }

    override func transcribeSamples(_ samples: [Float], previousText: String) async throws -> String {
        guard let context else { throw WhisperError.modelMissing }
        let language = Self.whisperLanguage(for: localeIdentifier)
        let prompt = Self.prompt(for: localeIdentifier, vocabulary: vocabulary, previousText: previousText)
        let beamSize = self.beamSize
        let raw = try await withTimeout(seconds: 60) {
            await Task.detached(priority: .userInitiated) {
                context.transcribe(samples, language: language, prompt: prompt, beamSize: beamSize)
            }.value
        }
        return Self.clean(raw, localeIdentifier: localeIdentifier)
    }

    nonisolated static func whisperLanguage(for localeIdentifier: String) -> String {
        if localeIdentifier == "zh-HK" { return "yue" }
        return String(localeIdentifier.prefix(2))
    }

    /// Whisper's prompt really does steer spelling, so the user's terms go in here.
    nonisolated static func prompt(for localeIdentifier: String, vocabulary: [String], previousText: String = "") -> String {
        var prompt: String
        switch localeIdentifier {
        case "zh-CN": prompt = "以下是普通话的句子，使用简体中文和中文标点。"
        case "zh-TW": prompt = "以下是國語的句子，使用繁體中文和中文標點。"
        case "zh-HK": prompt = "以下係廣東話嘅句子。"
        default: prompt = ""
        }
        if !vocabulary.isEmpty {
            prompt += (localeIdentifier.hasPrefix("zh") ? "常用词：" : " Terms: ") + vocabulary.joined(separator: localeIdentifier.hasPrefix("zh") ? "、" : ", ")
        }
        if !previousText.isEmpty {
            // The end of what was already said keeps wording and punctuation consistent across chunks.
            prompt += String(previousText.suffix(80))
        }
        return prompt
    }

    nonisolated private static let hallucinations = [
        "请不吝点赞", "订阅", "字幕由", "Amara.org", "谢谢观看", "感谢观看", "明镜与点点", "字幕志愿者",
    ]

    /// Whisper often writes ASCII punctuation inside Chinese; switch it to full-width next to Han characters.
    nonisolated private static let fullWidthRules: [(NSRegularExpression, String)] = [
        (",", "，"), ("\\?", "？"), ("!", "！"), (":", "："), (";", "；"),
    ].flatMap { ascii, wide in
        [
            (try! NSRegularExpression(pattern: "(?<=\\p{Han})\\s*\(ascii)\\s*"), wide),
            (try! NSRegularExpression(pattern: "\\s*\(ascii)\\s*(?=\\p{Han})"), wide),
        ]
    } + [
        // A full stop only after Han, so decimals and URLs stay intact.
        (try! NSRegularExpression(pattern: "(?<=\\p{Han})\\.(?!\\d)\\s*"), "。"),
    ]

    nonisolated static func clean(_ raw: String, localeIdentifier: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if localeIdentifier == "zh-CN" {
            text = text.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? text
        } else if localeIdentifier == "zh-TW" {
            text = text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text
        }
        if localeIdentifier.hasPrefix("zh") {
            for (pattern, replacement) in fullWidthRules {
                text = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
            }
        }
        // Drop a result that is nothing but a known "YouTube subtitle" hallucination.
        if text.count < 40, hallucinations.contains(where: { text.contains($0) }) { return "" }
        return text
    }
}
