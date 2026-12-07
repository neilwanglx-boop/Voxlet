import AppKit
import Combine
import SwiftUI

/// The macOS 27 SDK resolves `@State` to a macro whose plugin ships only with full Xcode.
/// This alias uses the classic property wrapper so the app still builds with just the Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

/// The regular app window. Closing it keeps dictation running from the menu bar.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private let settings: Settings
    private let modelStore: ModelStore
    private let engineUpdater: EngineUpdater
    private let cloudModelChecker: CloudModelChecker
    private var window: NSWindow?

    init(model: AppModel, settings: Settings, modelStore: ModelStore, engineUpdater: EngineUpdater, cloudModelChecker: CloudModelChecker) {
        self.model = model
        self.settings = settings
        self.modelStore = modelStore
        self.engineUpdater = engineUpdater
        self.cloudModelChecker = cloudModelChecker
    }

    func show(page: SidebarItem? = nil, settingsTab: SettingsTab? = nil) {
        if let page { model.page = page }
        if let settingsTab { model.settingsTab = settingsTab }
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        if !settings.showDockIcon {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: MainView(model: model, settings: settings, modelStore: modelStore, engineUpdater: engineUpdater, cloudModelChecker: cloudModelChecker))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        let window = NSWindow(contentViewController: hosting)
        window.title = "Voxlet"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 940, height: 660))
        window.center()
        window.setFrameAutosaveName("MainWindow")
        window.delegate = self
        return window
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var settings: Settings
    let modelStore: ModelStore
    let engineUpdater: EngineUpdater
    let cloudModelChecker: CloudModelChecker
    private let permissionTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $model.page) { item in
                Label(item.title, systemImage: item.icon)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    StatusBadge(model: model)
                    Text("\(Languages.name(for: settings.localeIdentifier)) · \(settings.engine.title) · \(settings.translateToEnglish ? L("输出英文", "English output") : settings.aiProofread ? L("AI 校对", "AI proofreading") : (settings.engine.isOnline ? L("云端", "Cloud") : L("离线", "Offline")))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
        } detail: {
            switch model.page ?? .home {
            case .home: HomeView(model: model, settings: settings, engineUpdater: engineUpdater, cloudModelChecker: cloudModelChecker)
            case .history: HistoryView(settings: settings)
            case .vocabulary: VocabularyView(settings: settings)
            case .settings: SettingsView(model: model, settings: settings, modelStore: modelStore, engineUpdater: engineUpdater, cloudModelChecker: cloudModelChecker)
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        .onReceive(permissionTimer) { _ in model.refreshPermissions() }
        // Every string comes from L(...); rebuilding the whole tree redraws it all in the new language.
        .id(settings.interfaceLanguage)
    }
}

// MARK: - Shared pieces

struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

struct KeyCap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 17, weight: .semibold, design: .rounded))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.18), radius: 0, y: 2)
            )
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.15)))
    }
}

struct StatusBadge: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(model.statusColor)
                .frame(width: 8, height: 8)
            Text(model.statusText)
                .font(.callout)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(model.statusColor.opacity(0.13)))
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void
    /// Extra guidance shown only while the permission is missing.
    var help: String?
    /// Shows the app in Finder so it can be dragged into the System Settings list.
    var reveal: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.title2)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                if !granted, let help {
                    Text(help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if granted {
                Text(L("已允许", "Allowed")).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    if let reveal {
                        Button(L("在访达中显示 app", "Show app in Finder"), action: reveal)
                    }
                    Button(L("去允许", "Allow…"), action: action).buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

enum Format {
    static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return "\(Int(seconds)) " + L("秒", "s") }
        if seconds < 3600 { return "\(Int(seconds / 60)) " + L("分钟", "min") }
        return String(format: "%.1f ", seconds / 3600) + L("小时", "h")
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return L("今天", "Today") }
        if calendar.isDateInYesterday(date) { return L("昨天", "Yesterday") }
        return date.formatted(.dateTime.locale(InterfaceLanguage.locale).month().day().weekday(.wide))
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
