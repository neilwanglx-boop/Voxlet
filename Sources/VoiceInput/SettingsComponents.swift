import SwiftUI

struct QwenASRModelPicker: View {
    @Binding var selection: String
    @ObservedObject var checker: CloudModelChecker
    @ViewState private var customMode = false

    private static let customTag = "__custom__"

    private var trimmed: String {
        selection.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var options: [String] {
        checker.availableASRModels
    }

    private var isCustom: Bool {
        customMode || (!trimmed.isEmpty && !options.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
    }

    private var pickerBinding: Binding<String> {
        Binding {
            isCustom ? Self.customTag : (trimmed.isEmpty ? DashScopeConfig.defaultASRModel : trimmed)
        } set: { newValue in
            if newValue == Self.customTag {
                customMode = true
            } else {
                customMode = false
                selection = newValue
            }
        }
    }

    var body: some View {
        Picker(L("语音识别模型", "ASR model"), selection: pickerBinding) {
            ForEach(options, id: \.self) { model in
                Text(label(for: model)).tag(model)
            }
            Text(L("自定义模型名…", "Custom model ID…")).tag(Self.customTag)
        }
        if isCustom {
            TextField(L("自定义模型名", "Custom model ID"), text: $selection,
                      prompt: Text(DashScopeConfig.defaultASRModel))
        }
    }

    private func label(for model: String) -> String {
        if model == options.first {
            return model + L("（最新推荐）", " (latest, recommended)")
        }
        if model == "qwen3-asr-flash" {
            return model + L("（按秒计费）", " (per-second)")
        }
        return model
    }
}

struct QwenModelPicker: View {
    @Binding var selection: String
    @ObservedObject var checker: CloudModelChecker

    private var options: [String] {
        let base = checker.availableTextModels
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || base.contains(trimmed) {
            return base
        }
        return [trimmed] + base
    }

    var body: some View {
        Picker(L("千问文本模型", "Qwen text model"), selection: $selection) {
            ForEach(options, id: \.self) { model in
                Text(model == DashScopeConfig.defaultTextModel ? model + L("（最新推荐）", " (latest, recommended)") : model).tag(model)
            }
        }
        HStack {
            Spacer()
            if checker.isBusy {
                ProgressView().controlSize(.small)
            } else {
                Button(L("刷新列表", "Refresh List")) {
                    Task { await checker.checkNow(automatic: false) }
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
    }
}

/// Chooses the OpenAI model from the ones this key can use (asked each time Settings opens), with a tested short
/// list to fall back on. The current choice stays listed even if the key's list doesn't include it.
struct OpenAIModelPicker: View {
    @Binding var selection: String
    @ViewState private var models = AI.suggestedOpenAIModels
    @ViewState private var loading = false
    @ViewState private var note: String?

    var body: some View {
        Picker(L("OpenAI 模型", "OpenAI model"), selection: $selection) {
            ForEach(options, id: \.self) { model in
                Text(model == AIProvider.defaultOpenAIModel ? model + L("（推荐）", " (recommended)") : model).tag(model)
            }
        }
        .task { await load() }
        HStack {
            Text(note ?? "").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Button(L("刷新列表", "Refresh List")) { Task { await load() } }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
    }

    private var options: [String] {
        models.contains(selection) ? models : [selection] + models
    }

    private func load() async {
        guard AI.hasKey(for: .openAI) else {
            note = L("填好 OpenAI 密钥后，这里会列出它能用的全部模型。", "Once an OpenAI key is saved, every model it can use is listed here.")
            return
        }
        loading = true
        do {
            let fetched = try await AI.openAIModels()
            if !fetched.isEmpty { models = fetched }
            note = L("共 \(fetched.count) 个可用模型。换了模型后，可以点上面 OpenAI 密钥旁的「测试」试一下速度。",
                     "\(fetched.count) models available. After switching, click Test next to the OpenAI key to try its speed.")
        } catch {
            note = L("获取模型列表失败，先显示常用的几个：", "Couldn't load the model list; showing common ones: ") + error.localizedDescription
        }
        loading = false
    }
}

struct DeepSeekModelPicker: View {
    @Binding var selection: String
    @ViewState private var models = AI.suggestedDeepSeekModels
    @ViewState private var loading = false
    @ViewState private var note: String?
    @ViewState private var customMode = false

    private static let customTag = "__custom__"

    private var trimmed: String {
        selection.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isCustom: Bool {
        customMode || (!trimmed.isEmpty && !models.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame })
    }

    private var pickerBinding: Binding<String> {
        Binding {
            isCustom ? Self.customTag : (trimmed.isEmpty ? AIProvider.defaultDeepSeekModel : trimmed)
        } set: { newValue in
            if newValue == Self.customTag {
                customMode = true
            } else {
                customMode = false
                selection = newValue
            }
        }
    }

    var body: some View {
        Picker(L("DeepSeek 模型", "DeepSeek model"), selection: pickerBinding) {
            ForEach(models, id: \.self) { model in
                Text(model == AIProvider.defaultDeepSeekModel ? model + L("（推荐）", " (recommended)") : model).tag(model)
            }
            Text(L("自定义模型名…", "Custom model ID…")).tag(Self.customTag)
        }
        .task { await load() }
        if isCustom {
            TextField(L("自定义模型名", "Custom model ID"), text: $selection,
                      prompt: Text(AIProvider.defaultDeepSeekModel))
        }
        HStack {
            Text(note ?? "").font(.caption).foregroundStyle(.secondary)
            Spacer()
            if loading {
                ProgressView().controlSize(.small)
            } else {
                Button(L("刷新列表", "Refresh List")) { Task { await load() } }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
    }

    private func load() async {
        guard AI.hasKey(for: .deepSeek) else {
            note = L("填好 DeepSeek 密钥后，这里会自动加载可用的模型列表。", "Once a DeepSeek key is saved, available models load here automatically.")
            return
        }
        loading = true
        do {
            let fetched = try await AI.deepSeekModels()
            if !fetched.isEmpty { models = fetched }
            note = L("共 \(fetched.count) 个可用模型。", "\(fetched.count) models available.")
        } catch {
            note = L("获取模型列表失败，先显示常用的几个：", "Couldn't load the model list; showing common ones: ") + error.localizedDescription
        }
        loading = false
    }
}

/// Enter, test or remove one service's API key. The key itself is only ever shown as its last four characters.
struct AIKeyRow: View {
    enum TestMode {
        case translate
        case asr
    }

    let provider: AIProvider
    @ObservedObject var settings: Settings
    var testMode: TestMode = .translate
    @ViewState private var draft = ""
    @ViewState private var status: String?
    @ViewState private var testing = false

    var body: some View {
        let _ = settings.apiKeyRevision
        let savedHint = AI.savedKeyHint(for: provider)
        VStack(alignment: .leading, spacing: 6) {
            if let savedHint {
                HStack {
                    Text(L("\(provider.name) API 密钥", "\(provider.name) API key"))
                    Spacer()
                    Text(L("已保存（\(savedHint)）", "Saved (\(savedHint))")).foregroundStyle(.secondary)
                    Button(testing ? L("测试中…", "Testing…") : L("测试", "Test"), action: test).disabled(testing)
                    Button(L("删除", "Delete"), role: .destructive) {
                        AI.deleteKey(for: provider)
                        status = nil
                    }
                }
            } else {
                HStack {
                    SecureField(L("\(provider.name) API 密钥", "\(provider.name) API key"), text: $draft,
                                prompt: Text(L("粘贴 \(provider.name) API 密钥（sk-…，在 \(provider.console) 创建）", "Paste your \(provider.name) API key (sk-…, from \(provider.console))")))
                    Button(L("保存", "Save"), action: save)
                        .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if let status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func save() {
        do {
            try AI.saveKey(draft, for: provider)
            draft = ""
            test()
        } catch {
            status = L("保存失败：\(error.localizedDescription)", "Couldn't save: \(error.localizedDescription)")
        }
    }

    private func test() {
        testing = true
        status = L("正在测试…", "Testing…")
        Task {
            let started = Date()
            do {
                switch testMode {
                case .asr:
                    let transcript = try await QwenCloudASREngine.testConnection()
                    let elapsed = Date().timeIntervalSince(started)
                    status = transcript.isEmpty
                        ? String(format: L("连接正常（%.1f 秒）", "Connected (%.1f s)"), elapsed)
                        : String(format: L("识别正常（%.1f 秒）：%@", "Recognized (%.1f s): %@"), elapsed, transcript)
                case .translate:
                    let english = try await AI.translate("你好，今天下午的会议改到三点了，麻烦大家准时参加。", tone: .workplace, appName: nil, only: provider)
                    status = String(format: L("连接正常（%.1f 秒）：%@", "Connected (%.1f s): %@"), Date().timeIntervalSince(started), english)
                }
            } catch {
                status = L("测试失败：\(error.localizedDescription)", "Test failed: \(error.localizedDescription)")
            }
            testing = false
        }
    }
}

/// One downloadable model: select it, download it with progress, or delete its files.
struct ModelRow: View {
    let model: any DownloadableModel
    @ObservedObject var store: ModelStore
    let selected: Bool
    var select: () -> Void = {}

    var body: some View {
        // Read so the row refreshes when files are added or removed.
        let _ = store.revision
        let downloaded = model.isDownloaded
        HStack(spacing: 12) {
            Image(systemName: selected && downloaded ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected && downloaded ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title).fontWeight(.medium)
                Text("\(model.sizeText) · \(model.detail)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let error = store.errors[model.storageID] {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            if let progress = store.progress[model.storageID] {
                ProgressView(value: progress)
                    .frame(width: 90)
                Text("\(Int(progress * 100))%")
                    .font(.caption)
                    .monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
                Button(L("取消", "Cancel")) { store.cancel(model) }
            } else if downloaded {
                if selected {
                    Text(L("使用中", "In use")).foregroundStyle(.secondary)
                } else {
                    Button(L("使用", "Use"), action: select)
                }
                Button {
                    store.delete(model)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help(L("删除模型文件，释放 \(model.sizeText)", "Delete the model files and free \(model.sizeText)"))
            } else {
                Button(L("下载", "Download")) { store.download(model) }
            }
        }
    }
}
