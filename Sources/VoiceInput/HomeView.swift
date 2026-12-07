import SwiftUI

struct HomeView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    @ObservedObject var engineUpdater: EngineUpdater
    @ObservedObject var cloudModelChecker: CloudModelChecker
    @ViewState private var practiceText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                if !model.microphoneGranted || !model.accessibilityGranted || model.modelState == .needsAPIKey || model.modelState == .needsDownload {
                    setupCard
                }
                if case .ready(let candidate) = engineUpdater.state {
                    engineUpdateCard(candidate)
                }
                if case .available(let candidate) = cloudModelChecker.state {
                    cloudModelUpdateCard(candidate)
                }
                stats
                practiceCard
                recentCard
            }
            .padding(32)
            .frame(maxWidth: 880, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(L("首页", "Home"))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(L("按住", "Hold"))
                KeyCap(label: settings.hotkey.title)
                Text(L("开始说话", "and speak"))
            }
            .font(.system(size: 30, weight: .bold))
            Text(L("松开后，文字会自动输入到光标所在的位置。快速按两下进入免手持模式，按 Esc 取消。", "Release and the text is typed where your cursor is. Double-press for hands-free mode; Esc cancels."))
                .foregroundStyle(.secondary)
            StatusBadge(model: model)
        }
    }

    private var setupCard: some View {
        Card {
            Label(L("还差几步就能用了", "A few steps before you can start"), systemImage: "checklist")
                .font(.headline)
            PermissionRow(
                title: L("麦克风", "Microphone"),
                detail: L("用来听你说话；本地引擎不上传音频，云端引擎仅发送至你配置的 API。", "To hear you. Local engines stay on this Mac; cloud engines send audio only to the API you configured."),
                granted: model.microphoneGranted,
                action: Permissions.requestMicrophoneOrOpenSettings
            )
            Divider()
            PermissionRow(
                title: L("辅助功能", "Accessibility"),
                detail: L("用来监听快捷键，并把文字输入到其他 app。", "To watch for the hotkey and type into other apps."),
                granted: model.accessibilityGranted,
                action: Permissions.requestAccessibility,
                help: Permissions.accessibilityHelp,
                reveal: Permissions.revealAppInFinder
            )
            Divider()
            modelSetupRow
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.45)))
    }

    @ViewBuilder
    private var modelSetupRow: some View {
        if settings.engine == .qwenCloud {
            let ready = model.modelState != .needsAPIKey
            HStack(spacing: 12) {
                Image(systemName: ready ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(ready ? .green : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("千问 API 密钥", "Qwen API Key")).fontWeight(.medium)
                    Text(L("默认使用千问云端识别，填写百炼密钥即可开始；也可以切换为离线 Whisper。",
                           "Qwen Cloud is the default—add your DashScope key to begin, or switch to offline Whisper."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.modelState == .needsAPIKey {
                    HStack(spacing: 8) {
                        Button(L("改用离线 Whisper", "Use Offline Whisper")) {
                            settings.engine = .whisper
                            model.settingsTab = .speech
                            model.page = .settings
                        }
                        .buttonStyle(.bordered)
                        Button(L("填写密钥", "Add Key")) {
                            model.settingsTab = .api
                            model.page = .settings
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        } else {
            let ready = model.modelState != .needsDownload
            HStack(spacing: 12) {
                Image(systemName: ready ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(ready ? .green : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Whisper 离线模型", "Whisper Offline Model")).fontWeight(.medium)
                    Text(L("下载一次模型文件后即可完全离线识别。",
                           "Download a model once for completely offline recognition."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.modelState == .needsDownload {
                    Button(L("去下载模型", "Download Model")) {
                        model.settingsTab = .speech
                        model.page = .settings
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func engineUpdateCard(_ candidate: EngineUpdater.Candidate) -> some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: "bolt.fill")
                    .font(.title2)
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("发现更快的语音引擎", "A faster speech engine is available")).font(.headline)
                    Text(L("\(candidate.runtime.name) \(candidate.tag) 实测识别快 \(candidate.percentFaster)%，结果一致。更新后会自动重启，权限不受影响。", "\(candidate.runtime.name) \(candidate.tag) measured \(candidate.percentFaster)% faster with the same results. Voxlet restarts after updating; permissions stay."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("更新并重启", "Update and Restart")) { engineUpdater.applyUpdate() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func cloudModelUpdateCard(_ candidate: CloudModelChecker.Candidate) -> some View {
        Card {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("发现新的千问语音模型", "New Qwen speech model available")).font(.headline)
                    let preview = candidate.sampleText.isEmpty ? "" : L("，试测结果：「\(candidate.sampleText)」", ", test clip: \"\(candidate.sampleText)\"")
                    Text(String(format: L("阿里云百炼推出了 %@，已实测可用（耗时 %.1f 秒）%@。",
                                          "Alibaba DashScope released %@, verified in %.1f s%@."),
                                candidate.modelID, candidate.seconds, preview))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Button(L("暂不", "Not Now")) { cloudModelChecker.dismiss(candidate) }
                    Button(L("一键切换", "Switch Now")) { cloudModelChecker.apply(candidate) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private var stats: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 14) {
            StatCard(title: L("累计字数", "Words"), value: settings.totalWords.formatted(), icon: "character.cursor.ibeam", tint: .blue)
            StatCard(title: L("听写次数", "Dictations"), value: settings.totalSessions.formatted(), icon: "waveform", tint: .purple)
            StatCard(title: L("节省时间", "Time saved"), value: Format.duration(settings.savedSeconds), icon: "clock", tint: .green)
            StatCard(title: L("平均语速", "Speaking speed"), value: averageSpeed, icon: "speedometer", tint: .orange)
        }
    }

    private var averageSpeed: String {
        guard settings.totalSeconds > 1 else { return "—" }
        return L("\(Int(Double(settings.totalWords) / settings.totalSeconds * 60)) 字/分", "\(Int(Double(settings.totalWords) / settings.totalSeconds * 60)) /min")
    }

    private var practiceCard: some View {
        Card {
            HStack {
                Label(L("在这里试一试", "Try it here"), systemImage: "text.cursor").font(.headline)
                Spacer()
                if !practiceText.isEmpty {
                    Button(L("清空", "Clear")) { practiceText = "" }.buttonStyle(.borderless)
                }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $practiceText)
                    .font(.system(size: 15))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                if practiceText.isEmpty {
                    Text(L("点一下这里，然后按住 \(settings.hotkey.title) 说一句话…", "Click here, then hold \(settings.hotkey.title) and say something…"))
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }
            .frame(height: 120)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        }
    }

    private var recentCard: some View {
        Card {
            HStack {
                Label(L("最近记录", "Recent"), systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                if !settings.history.isEmpty {
                    Button(L("查看全部", "See All")) { model.page = .history }.buttonStyle(.link)
                }
            }
            if settings.history.isEmpty {
                Text(L("还没有记录。你说的第一句话会出现在这里。", "Nothing yet. Your first dictation will show up here."))
                    .foregroundStyle(.secondary)
            } else {
                let recent = Array(settings.history.prefix(4))
                ForEach(recent) { entry in
                    HistoryRow(entry: entry, settings: settings)
                    if entry.id != recent.last?.id { Divider() }
                }
            }
        }
    }
}

struct StatCard: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color

    var body: some View {
        Card {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background(Circle().fill(tint.opacity(0.14)))
            Text(value)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
