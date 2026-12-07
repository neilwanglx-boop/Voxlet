import AppKit
import SwiftUI

@MainActor
final class OverlayModel: ObservableObject {
    enum Phase: Equatable {
        case listening
        case processing
        case message(String, icon: String)
    }

    /// Newest level first; the waveform mirrors these outward from the centre.
    static let levelCount = 11

    @Published var phase: Phase = .listening
    @Published var text = ""
    @Published var locked = false
    @Published var placeholder = L("请说话…", "Speak now…")
    @Published var visible = false
    @Published var startedAt = Date()
    @Published var levels = [CGFloat](repeating: 0, count: OverlayModel.levelCount)

    func reset() {
        phase = .listening
        text = ""
        locked = false
        startedAt = Date()
        levels = [CGFloat](repeating: 0, count: Self.levelCount)
    }

    func push(level: Float) {
        // Ease toward the new value so bars move smoothly instead of flickering.
        let previous = levels.first ?? 0
        let eased = previous * 0.35 + CGFloat(level) * 0.65
        levels.insert(eased, at: 0)
        levels.removeLast()
    }
}

/// Floating pill near the bottom of the screen. It never takes focus, so paste still lands in the user's app.
@MainActor
final class OverlayController {
    let model = OverlayModel()
    private let panel: NSPanel
    private let size = NSSize(width: 640, height: 120)
    private var hideTask: Task<Void, Never>?

    init() {
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: OverlayView(model: model))
    }

    func show() {
        hideTask?.cancel()
        if !panel.isVisible {
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 40))
            }
            panel.orderFrontRegardless()
        }
        model.visible = true
    }

    func hide() {
        model.visible = false
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .milliseconds(260))
            guard !Task.isCancelled else { return }
            panel.orderOut(nil)
        }
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel

    private static let accent = LinearGradient(
        colors: [Color(red: 0.33, green: 0.85, blue: 1.0), Color(red: 0.55, green: 0.45, blue: 1.0), Color(red: 1.0, green: 0.42, blue: 0.75)],
        startPoint: .leading,
        endPoint: .trailing
    )

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            pill
                .scaleEffect(model.visible ? 1 : 0.86, anchor: .bottom)
                .opacity(model.visible ? 1 : 0)
                .offset(y: model.visible ? 0 : 14)
                .animation(.spring(response: 0.32, dampingFraction: 0.78), value: model.visible)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 16)
    }

    private var pill: some View {
        HStack(spacing: 12) {
            leading
            content
            trailing
        }
        .padding(.leading, 10)
        .padding(.trailing, 18)
        .frame(height: 52)
        .background {
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.black.opacity(0.78))
                // Soft coloured glow while listening.
                Capsule()
                    .fill(Self.accent)
                    .opacity(model.phase == .listening ? 0.16 : 0)
                    .blur(radius: 18)
            }
        }
        .overlay {
            Capsule().strokeBorder(
                LinearGradient(colors: [.white.opacity(0.28), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
                lineWidth: 1
            )
        }
        .clipShape(Capsule())
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .foregroundStyle(.white)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.phase)
        .animation(.easeOut(duration: 0.2), value: model.text)
    }

    @ViewBuilder
    private var leading: some View {
        switch model.phase {
        case .listening:
            RecordingOrb(level: model.levels.first ?? 0, locked: model.locked)
        case .processing:
            Spinner(style: Self.accent)
        case .message(_, let icon):
            ZStack {
                Circle().fill(Color.white.opacity(0.1))
                Image(systemName: icon).font(.system(size: 15, weight: .semibold))
            }
            .frame(width: 34, height: 34)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .listening:
            HStack(spacing: 12) {
                MirroredWaveform(levels: model.levels, style: Self.accent)
                if model.text.isEmpty {
                    Text(model.locked ? L("免手持 · 再按一次结束", "Hands-free · press again to finish") : model.placeholder)
                        .foregroundStyle(.white.opacity(0.55))
                } else {
                    liveText(model.text)
                }
            }
        case .processing:
            HStack(spacing: 8) {
                if model.text.isEmpty {
                    Text(L("正在识别…", "Transcribing…")).foregroundStyle(.white.opacity(0.75))
                } else {
                    liveText(model.text).opacity(0.7)
                }
            }
        case .message(let message, _):
            Text(message)
                .lineLimit(1)
        }
    }

    /// Fixed width so the pill grows once when words appear, then stays put; long text fades out on the left.
    private func liveText(_ text: String) -> some View {
        let fadeStart = text.count > 16 ? 0.12 : 0
        return Text(text)
            .lineLimit(1)
            .truncationMode(.head)
            .frame(width: 240, alignment: .leading)
            .mask(
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: fadeStart)], startPoint: .leading, endPoint: .trailing)
            )
    }

    @ViewBuilder
    private var trailing: some View {
        if model.phase == .listening {
            TimelineView(.periodic(from: model.startedAt, by: 1)) { context in
                Text(elapsed(at: context.date))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private func elapsed(at date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(model.startedAt)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Red dot that breathes with your voice; turns into an orange lock in hands-free mode.
private struct RecordingOrb: View {
    let level: CGFloat
    let locked: Bool

    var body: some View {
        let color: Color = locked ? .orange : Color(red: 1.0, green: 0.27, blue: 0.35)
        ZStack {
            Circle()
                .fill(color.opacity(0.22))
                .scaleEffect(1 + level * 0.55)
            Circle()
                .fill(RadialGradient(colors: [color.opacity(0.95), color], center: .topLeading, startRadius: 1, endRadius: 22))
                .frame(width: 22, height: 22)
                .shadow(color: color.opacity(0.7), radius: 6)
            Image(systemName: locked ? "lock.fill" : "mic.fill")
                .font(.system(size: 10, weight: .bold))
        }
        .frame(width: 34, height: 34)
        .animation(.easeOut(duration: 0.12), value: level)
    }
}

/// Bars grow outward from the centre, newest sound in the middle; one gradient spans the whole row.
private struct MirroredWaveform: View {
    let levels: [CGFloat]
    let style: LinearGradient

    var body: some View {
        let bars = Array(levels.reversed()) + levels
        Rectangle()
            .fill(style)
            .mask {
                HStack(alignment: .center, spacing: 3) {
                    ForEach(bars.indices, id: \.self) { index in
                        Capsule().frame(width: 3, height: 4 + bars[index] * 26)
                    }
                }
            }
            .frame(width: CGFloat(bars.count) * 6 - 3, height: 30)
            .animation(.easeOut(duration: 0.1), value: levels)
    }
}

/// Rotating gradient arc shown while the transcript is being finalised.
private struct Spinner: View {
    let style: LinearGradient

    var body: some View {
        TimelineView(.animation) { context in
            let angle = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            ZStack {
                Circle().stroke(Color.white.opacity(0.12), lineWidth: 3)
                Circle()
                    .trim(from: 0, to: 0.7)
                    .stroke(style, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(angle))
            }
            .frame(width: 22, height: 22)
        }
        .frame(width: 34, height: 34)
    }
}
