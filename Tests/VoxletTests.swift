import Foundation

// Minimal test-only stand-ins so pure-logic tests run without linking Vendor/whisper.framework.
enum EngineRuntime: String {
    case whisper
}

enum WhisperModel: String, CaseIterable, DownloadableModel {
    case turbo
    var title: String { rawValue }
    var detail: String { "" }
    var storageID: String { rawValue }
    var directory: URL { ModelStore.directory }
    var files: [ModelFile] { [] }
}

@main
@MainActor
enum VoxletTests {
    private static var passed = 0
    private static var failed = 0

    static func main() {
        testRemoveFillers()
        testNormalize()
        testVocabulary()
        testTranscriptCleaner()
        testWordCount()
        testProofreadGuard()
        testDashScopeCatalog()
        testTrimSilence()
        testCorrectionFinder()
        testQwenStreamingModel()
        testDeepSeekDefaults()

        print("VoxletTests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String, line: UInt = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL (line \(line)): \(message)\n", stderr)
        }
    }

    private static func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String, line: UInt = #line) {
        if actual == expected {
            passed += 1
        } else {
            failed += 1
            fputs("FAIL (line \(line)) [\(label)]: expected \(expected), got \(actual)\n", stderr)
        }
    }

    // 1. TextCleaner.removeFillers
    private static func testRemoveFillers() {
        checkEqual(TextCleaner.removeFillers("嗯，我觉得，呃，今天可以上线。"), "我觉得，今天可以上线。", "chinese fillers")
        checkEqual(TextCleaner.removeFillers("Um, let's ship it uh today."), "Let's ship it today.", "english fillers")
        checkEqual(TextCleaner.removeFillers("明天上午十点在三号会议室开会。"), "明天上午十点在三号会议室开会。", "normal prose preserved")
    }

    // 2. TextCleaner.normalize
    private static func testNormalize() {
        checkEqual(TextCleaner.normalize("今天下午3:00开会", localeIdentifier: "zh-CN"), "今天下午3点开会", "zh 3:00")
        checkEqual(TextCleaner.normalize("今天下午3:30开会", localeIdentifier: "zh-CN"), "今天下午3点半开会", "zh 3:30")
        checkEqual(TextCleaner.normalize("Meet at 3:00", localeIdentifier: "en-US"), "Meet at 3:00", "en unchanged")
    }

    // 3. Vocabulary.apply
    private static func testVocabulary() {
        let vocab = Vocabulary(lines: ["V09", "PR1", "思维复 → Swift"])
        checkEqual(vocab.apply(to: "V零九的思维复"), "V09的Swift", "code + arrow rule")
        checkEqual(vocab.apply(to: "P R one 准备好了"), "PR1 准备好了", "spaced english code")
        checkEqual(vocab.apply(to: "今天跑了一点零九分"), "今天跑了一点零九分", "no false positive on normal number")
    }

    // 4. TranscriptCleaner.clean
    private static func testTranscriptCleaner() {
        let cleaned = TranscriptCleaner.clean(
            "API AND MACOS WORK",
            localeIdentifier: "en-US",
            vocabulary: ["macOS"],
            lowercaseCapitals: true
        )
        checkEqual(cleaned, "API and macOS work", "acronyms + vocab casing")
        let traditional = TranscriptCleaner.clean("软件开发", localeIdentifier: "zh-TW")
        checkEqual(traditional, "軟件開發", "zh-TW conversion")
    }

    // 5. TextStats.wordCount
    private static func testWordCount() {
        checkEqual(TextStats.wordCount("我用Swift写了一个macOS应用"), 10, "mixed zh + en wordCount")
        checkEqual(TextStats.wordCount("Hello, world! 123"), 3, "english + number")
        checkEqual(TextStats.wordCount(""), 0, "empty")
    }

    // 6. AI.looksProofread (proofread guard)
    private static func testProofreadGuard() {
        check(AI.looksProofread("明天下午三点在排查一下问题。", original: "明天下午三点再排查一下问题"), "typo + punctuation accepted")
        check(AI.looksProofread("你明天下午有空吗？", original: "你明天下午有空吗"), "question preserved")
        check(!AI.looksProofread("我明天下午有空。", original: "你明天下午有空吗"), "question turned answer rejected")
        check(!AI.looksProofread(String(repeating: "多出的回答", count: 20), original: "太长了"), "overlong reply rejected")
    }

    // 7. DashScopeModelCatalog
    private static func testDashScopeCatalog() {
        check(DashScopeModelCatalog.versionTuple(of: "qwen3-asr-flash") == (3, 0, 0), "version qwen3")
        check(DashScopeModelCatalog.versionTuple(of: "qwen-audio-3.1-asr-flash") == (3, 1, 0), "version 3.1")
        check(DashScopeModelCatalog.isNewerASR("qwen-audio-3.1-asr-flash", than: "qwen3-asr-flash"), "3.1 > 3.0")
        check(!DashScopeModelCatalog.isNewerASR("qwen3-asr-flash", than: "qwen-audio-3.1-asr-flash"), "3.0 !> 3.1")

        let entries: [DashScopeModelCatalog.ModelEntry] = [
            .init(id: "qwen3-asr-flash", created: 100),
            .init(id: "qwen-audio-3.1-asr-flash-streaming", created: 200),
            .init(id: "qwen-audio-3.1-asr-flash", created: 200),
            .init(id: "qwen3.8-flash", created: 300),
            .init(id: "qwen3.8-flash-2026-03-01", created: 250),
            .init(id: "qwen-plus", created: 150),
        ]
        checkEqual(DashScopeModelCatalog.filterASRModels(entries), ["qwen-audio-3.1-asr-flash", "qwen3-asr-flash"], "filterASRModels")
        checkEqual(DashScopeModelCatalog.filterTextModels(entries), ["qwen3.8-flash", "qwen-plus"], "filterTextModels")
    }

    // 8. LocalSpeechEngine.trimSilence
    private static func testTrimSilence() {
        let shortSamples = [Float](repeating: 0.0001, count: 16_000 * 3)
        checkEqual(LocalSpeechEngine.trimSilence(shortSamples).count, shortSamples.count, "short clip <= 5s preserved")

        var longSamples = [Float](repeating: 0, count: 16_000 * 6)
        for i in (16_000 * 2)..<(16_000 * 4) {
            longSamples[i] = 0.05
        }
        let trimmedLong = LocalSpeechEngine.trimSilence(longSamples)
        check(trimmedLong.count >= 16_000 * 2 + 16_000 * 80 / 100 - 1600, "long clip keeps 0.40s margins")
        check(trimmedLong.count < longSamples.count, "long clip trims outer silence")

        let pureSilenceLong = [Float](repeating: 0, count: 16_000 * 6)
        checkEqual(LocalSpeechEngine.trimSilence(pureSilenceLong).count, 0, "pure silence long clip returns empty")
    }

    // 9. CorrectionFinder
    private static func testCorrectionFinder() {
        let typo = CorrectionFinder.find(original: "我们去宁博市开会", corrected: "我们去宁波市开会", translated: false)
        check(!typo.pairs.isEmpty, "learns pinyin-similar typo")

        let number = CorrectionFinder.find(original: "明天三点开会", corrected: "明天四点开会", translated: false)
        check(number.pairs.isEmpty, "ignores number edit")

        let rewrite = CorrectionFinder.find(original: "今天去吃饭", corrected: "明天晚上回上海看电影然后加班", translated: false)
        check(rewrite.pairs.isEmpty, "ignores rewrite")
    }

    // 10. QwenCloudASREngine.streamingModel
    private static func testQwenStreamingModel() {
        checkEqual(QwenCloudASREngine.streamingModel(for: "qwen-audio-3.1-asr-flash"), "qwen-audio-3.1-asr-flash-streaming", "3.1 streaming model")
        checkEqual(QwenCloudASREngine.streamingModel(for: "qwen3-asr-flash"), nil, "qwen3 has no streaming variant")
    }

    // 11. DeepSeek model defaults
    private static func testDeepSeekDefaults() {
        UserDefaults.standard.removeObject(forKey: AIProvider.deepSeekModelKey)
        checkEqual(AIProvider.deepSeek.model, "deepseek-flash", "default DeepSeek model")
        check(AI.suggestedDeepSeekModels.contains("deepseek-flash"), "suggested includes deepseek-flash")
        check(AI.suggestedDeepSeekModels.contains("deepseek-v4-pro"), "suggested includes deepseek-v4-pro")
    }
}
