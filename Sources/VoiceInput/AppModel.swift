import AppKit
import AVFoundation
import SwiftUI

enum SidebarItem: String, CaseIterable, Identifiable {
    case home
    case history
    case vocabulary
    case settings

    var id: SidebarItem { self }

    var title: String {
        switch self {
        case .home: return L("首页", "Home")
        case .history: return L("历史记录", "History")
        case .vocabulary: return L("词汇", "Vocabulary")
        case .settings: return L("设置", "Settings")
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .history: return "clock.arrow.circlepath"
        case .vocabulary: return "character.book.closed"
        case .settings: return "gearshape"
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case speech
    case textAI
    case api
    case general

    var id: String { rawValue }

    var title: String {
        switch self {
        case .speech: return L("语音", "Speech")
        case .textAI: return L("文字与 AI", "Text & AI")
        case .api: return L("API 服务", "API Keys")
        case .general: return L("通用", "General")
        }
    }
}

/// Live state shared by the menu bar controller and the main window.
@MainActor
final class AppModel: ObservableObject {
    enum Phase {
        case idle
        case recording
        case processing
    }

    enum ModelState: Equatable {
        case preparing
        case needsDownload
        case needsAPIKey
        case ready
        case failed(String)
    }

    @Published var phase: Phase = .idle
    @Published var modelState: ModelState = .preparing
    @Published var microphoneGranted = Permissions.microphoneGranted
    @Published var accessibilityGranted = Permissions.accessibilityGranted
    @Published var page: SidebarItem? = .home
    @Published var settingsTab: SettingsTab = .speech

    var modelStatusText: String {
        switch modelState {
        case .preparing: return L("正在准备识别模型…", "Preparing speech model…")
        case .needsDownload: return L("请先在设置里下载本地模型", "Download the local model in Settings first")
        case .needsAPIKey: return L("请先在「API 服务」填写千问密钥", "Add your Qwen API key in API Keys first")
        case .ready: return L("已就绪", "Ready")
        case .failed(let message): return L("模型不可用：", "Model unavailable: ") + message
        }
    }

    var statusText: String {
        switch phase {
        case .recording: return L("正在听写…", "Listening…")
        case .processing: return L("正在识别…", "Transcribing…")
        case .idle: return modelState == .ready ? L("就绪", "Ready") : modelStatusText
        }
    }

    var statusColor: Color {
        switch phase {
        case .recording: return .red
        case .processing: return .orange
        case .idle:
            switch modelState {
            case .ready: return .green
            case .failed: return .gray
            case .preparing, .needsDownload, .needsAPIKey: return .orange
            }
        }
    }

    func refreshPermissions() {
        let microphone = Permissions.microphoneGranted
        if microphone != microphoneGranted { microphoneGranted = microphone }
        let accessibility = Permissions.accessibilityGranted
        if accessibility != accessibilityGranted { accessibilityGranted = accessibility }
    }
}

enum Permissions {
    static var microphoneGranted: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    static func requestMicrophone(then completion: @escaping @MainActor () -> Void = {}) {
        AVAudioApplication.requestRecordPermission { _ in
            Task { @MainActor in completion() }
        }
    }

    /// Shows the system prompt the first time; after that the choice can only be changed in System Settings.
    static func requestMicrophoneOrOpenSettings() {
        if AVAudioApplication.shared.recordPermission == .undetermined {
            requestMicrophone()
        } else {
            openMicrophoneSettings()
        }
    }

    static var accessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    /// Adds the app to the Accessibility list and opens it so the user can flip the switch.
    static func requestAccessibility() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        openAccessibilitySettings()
    }

    static var accessibilityHelp: String {
        L("已经打开过开关但这里还没变绿？在列表里选中所有 Voxlet（或旧名 VoiceInput）点 − 删掉，再把 app 拖进列表、打开开关。",
          "Switched it on but it still isn't green? Select every Voxlet (or old VoiceInput) entry in the list, click −, then drag the app back in and switch it on.")
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private static func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}
