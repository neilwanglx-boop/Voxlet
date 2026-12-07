import SwiftUI

struct HistoryView: View {
    @ObservedObject var settings: Settings
    @ViewState private var query = ""
    @ViewState private var confirmingClear = false

    private struct DaySection: Identifiable {
        let id: String
        var entries: [HistoryEntry]
    }

    private var filtered: [HistoryEntry] {
        guard !query.isEmpty else { return settings.history }
        return settings.history.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    private var sections: [DaySection] {
        var result: [DaySection] = []
        for entry in filtered {
            let title = Format.day(entry.date)
            if result.last?.id == title {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append(DaySection(id: title, entries: [entry]))
            }
        }
        return result
    }

    var body: some View {
        Group {
            if settings.history.isEmpty {
                ContentUnavailableView(
                    L("还没有记录", "No history yet"),
                    systemImage: "waveform",
                    description: Text(L("按住快捷键说话，识别出的文字会保存在这里。", "Hold the hotkey and speak; what you dictate is kept here."))
                )
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                List {
                    ForEach(sections) { section in
                        Section(section.id) {
                            ForEach(section.entries) { entry in
                                HistoryRow(entry: entry, settings: settings)
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(L("历史记录", "History"))
        .searchable(text: $query, placement: .toolbar, prompt: L("搜索记录", "Search history"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(L("清空记录", "Clear History"), systemImage: "trash") { confirmingClear = true }
                    .disabled(settings.history.isEmpty)
            }
        }
        .confirmationDialog(L("清空全部历史记录？", "Clear all history?"), isPresented: $confirmingClear) {
            Button(L("清空", "Clear"), role: .destructive) { settings.clearHistory() }
        } message: {
            Text(L("此操作无法撤销，统计数据会保留。", "This can't be undone. Your stats are kept."))
        }
    }
}

struct HistoryRow: View {
    let entry: HistoryEntry
    @ObservedObject var settings: Settings
    @ViewState private var hovering = false
    @ViewState private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.text)
                    .font(.system(size: 14))
                    .textSelection(.enabled)
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
                if let original = entry.original {
                    Text(L("原文：\(original)", "Original: \(original)"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Button(action: copy) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .help(L("拷贝", "Copy"))
                Button { settings.deleteHistory(id: entry.id) } label: {
                    Image(systemName: "trash")
                }
                .help(L("删除", "Delete"))
            }
            .buttonStyle(.borderless)
            .opacity(hovering || copied ? 1 : 0)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(L("拷贝", "Copy"), action: copy)
            Button(L("删除", "Delete"), role: .destructive) { settings.deleteHistory(id: entry.id) }
        }
    }

    private var meta: String {
        var parts = [Format.time(entry.date)]
        if let app = entry.appName { parts.append(app) }
        parts.append(entry.original == nil ? L("\(TextStats.wordCount(entry.text)) 字", "\(TextStats.wordCount(entry.text)) words") : L("已译成英文", "Translated to English"))
        if entry.duration > 0 { parts.append(String(format: L("说了 %.1f 秒", "%.1f s of speech"), entry.duration)) }
        return parts.joined(separator: " · ")
    }

    private func copy() {
        Clipboard.copy(entry.text)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}
