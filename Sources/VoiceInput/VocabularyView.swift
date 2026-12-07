import SwiftUI

struct VocabularyView: View {
    @ObservedObject var settings: Settings
    @ObservedObject private var learner = CorrectionLearner.shared
    @ViewState private var rows: [VocabularyRow] = []
    @ViewState private var sample = ""
    @ViewState private var loaded = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L("让识别结果更准", "Make recognition more accurate")).font(.headline)
                    Text(L("左边填常被识别错的写法（多个用逗号隔开），右边填正确写法，识别完会自动替换。只填右边，就作为识别和 AI 校对时的参考词，比写替换规则更安全。像 V09、PR1 这样的代码，说成“V零九”“P R one”也会自动改对。", "Left: how it often comes out wrong (separate several with commas). Right: the correct spelling, swapped in after recognition. Fill in only the right side to give the term to the recognizer and AI proofreading as a hint, which is safer than a rule. Codes like V09 or PR1 also match spoken forms such as \"V零九\" or \"P R one\"."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            Section(L("词条", "Entries")) {
                if rows.isEmpty {
                    Text(L("还没有词条，点下面的「添加词条」开始。", "No entries yet. Click Add Entry below to start."))
                        .foregroundStyle(.secondary)
                }
                ForEach($rows) { $row in
                    HStack(spacing: 10) {
                        TextField(L("识别成", "Heard as"), text: $row.from, prompt: Text(L("例如：swt, 思维复", "e.g. swt, 思维复")))
                        Image(systemName: "arrow.right")
                            .foregroundStyle(.secondary)
                        TextField(L("正确写法", "Correct spelling"), text: $row.to, prompt: Text(L("例如：Swift", "e.g. Swift")))
                        if learner.isLearned(from: row.from, to: row.to) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.secondary)
                                .help(L("从你的改动里学到的", "Learned from your edits"))
                        }
                        Button {
                            learner.rowDeleted(from: row.from, to: row.to)
                            rows.removeAll { $0.id == row.id }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .help(L("删除", "Delete"))
                    }
                    .labelsHidden()
                }
                Button(L("添加词条", "Add Entry"), systemImage: "plus") {
                    rows.append(VocabularyRow())
                }
            }

            LearningSection(learner: learner)

            Section(L("试一试", "Try It")) {
                TextField(L("示例", "Sample"), text: $sample, prompt: Text(L("输入一句识别出来的话，例如：我刚用swt写了一个应用", "Type a recognized sentence, e.g. 我刚用swt写了一个应用")))
                    .labelsHidden()
                if !sample.isEmpty {
                    LabeledContent(L("替换后", "After replacement")) {
                        Text(Vocabulary(lines: lines).apply(to: sample))
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(L("词汇", "Vocabulary"))
        .onAppear {
            guard !loaded else { return }
            rows = settings.vocabulary.map(VocabularyRow.init(line:))
            loaded = true
        }
        .onChange(of: rows) {
            settings.vocabulary = lines
        }
        .onChange(of: settings.vocabulary) {
            // Learning adds entries while the page is open.
            if settings.vocabulary != lines { rows = settings.vocabulary.map(VocabularyRow.init(line:)) }
        }
    }

    private var lines: [String] {
        rows.compactMap(\.line)
    }
}

struct VocabularyRow: Identifiable, Equatable {
    var id = UUID()
    var from = ""
    var to = ""

    init() {}

    init(line: String) {
        (from, to) = Vocabulary.split(line)
    }

    /// The stored form, or nil while the right-hand side is still empty.
    var line: String? {
        let target = to.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return nil }
        let source = from.trimmingCharacters(in: .whitespaces)
        return source.isEmpty ? target : "\(source) → \(target)"
    }
}

/// Learning from the fixes made right after a dictation is pasted.
struct LearningSection: View {
    @ObservedObject var learner: CorrectionLearner
    @ViewState private var showLog = false

    var body: some View {
        Section {
            Picker(L("从你的改动里学习", "Learn from your edits"), selection: $learner.mode) {
                ForEach(CorrectionLearner.Mode.allCases) { Text($0.title).tag($0) }
            }
            if learner.mode == .learn {
                Picker(L("同一处改几次才加入", "Add after the same fix"), selection: $learner.threshold) {
                    Text(L("1 次", "Once")).tag(1)
                    Text(L("2 次（推荐）", "Twice (recommended)")).tag(2)
                    Text(L("3 次", "3 times")).tag(3)
                }
            }
            ForEach(learner.pending) { candidate in
                HStack {
                    Text(candidate.pair.display)
                    Spacer()
                    Text(learner.mode == .learn ? L("\(candidate.count)/\(learner.threshold) 次", "\(candidate.count) of \(learner.threshold)") : L("\(candidate.count) 次", "\(candidate.count)×"))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button(L("加入", "Add")) { learner.accept(candidate) }
                    Button(L("忽略", "Ignore")) { learner.dismiss(candidate) }
                }
            }
            DisclosureGroup(isExpanded: $showLog) {
                if learner.log.isEmpty {
                    Text(L("还没有记录。听写之后改一改，这里会写下读没读到、学了什么。", "Nothing yet. Edit a dictation and this shows whether the field could be read and what was learned."))
                        .foregroundStyle(.secondary)
                }
                ForEach(learner.log.prefix(60)) { entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(entry.date, format: .dateTime.month().day().hour().minute())
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(entry.app).foregroundStyle(.secondary)
                        Text(entry.message).textSelection(.enabled)
                    }
                    .font(.callout)
                }
                if !learner.log.isEmpty {
                    Button(L("清空记录", "Clear Log")) { learner.clearLog() }
                }
            } label: {
                Text(L("学习记录（\(learner.log.count)）", "Learning log (\(learner.log.count))"))
            }
        } header: {
            Text(L("从改动中学习", "Learn from Edits"))
        } footer: {
            Text(L("文字粘贴后的 1 分钟内，Voxlet 会看你在同一个输入框里把它改成了什么：只看它粘进去的那一段，只在本机，不上传。像是听错的词（读音相近、专有名词、代码）才学，改数字、改语法字、大段改写不学。删掉带 ✨ 的词条，以后不会再学。读不到输入框的软件：选中改好的词，按 \(LearnShortcut.display)。",
                   "For a minute after pasting, Voxlet looks at what you change in the same field: only the pasted part, on this Mac, nothing uploaded. Only likely mishearings are learned (similar sounds, names, codes), not changed numbers, grammar words or rewrites. Delete an entry marked ✨ and it won't be learned again. Where a field can't be read, select the corrected word and press \(LearnShortcut.display)."))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
