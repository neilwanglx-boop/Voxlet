import AppKit
import Carbon.HIToolbox

/// Watches one modifier key system-wide for hold-to-talk.
/// Global monitors only receive events once the app has Accessibility permission.
@MainActor
final class HotkeyMonitor {
    var hotkey: HotkeyChoice = .rightOption {
        didSet { isDown = false }
    }
    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// Any other key or modifier went down while we're listening; receives its key code.
    var onOtherKey: ((UInt16) -> Void)?
    /// Screen locked, switched session, or Mac went to sleep: reset and abort active dictation.
    var onSystemInterrupt: (() -> Void)?

    private var monitors: [Any] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var isDown = false

    /// Physical state of the configured modifier key family, used by the watchdog to catch missed key-up events.
    var isPhysicallyPressed: Bool {
        let cgFlags = CGEventSource.flagsState(.combinedSessionState)
        let nsFlags = NSEvent.modifierFlags
        switch hotkey {
        case .rightOption:
            return cgFlags.contains(.maskAlternate) || nsFlags.contains(.option)
        case .rightCommand:
            return cgFlags.contains(.maskCommand) || nsFlags.contains(.command)
        case .fn:
            return cgFlags.contains(.maskSecondaryFn) || nsFlags.contains(.function)
        }
    }

    func reset() {
        isDown = false
    }

    func start() {
        stop()
        add(NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlags(event)
        })
        add(NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlags(event)
            return event
        })
        add(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.onOtherKey?(event.keyCode)
        })
        add(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.onOtherKey?(event.keyCode)
            return event
        })

        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ] {
            workspaceObservers.append(
                wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.reset()
                        self?.onSystemInterrupt?()
                    }
                }
            )
        }

        let distCenter = DistributedNotificationCenter.default()
        distributedObservers.append(
            distCenter.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reset()
                    self?.onSystemInterrupt?()
                }
            }
        )
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers.removeAll()
        distributedObservers.forEach(DistributedNotificationCenter.default().removeObserver)
        distributedObservers.removeAll()
        isDown = false
    }

    private func add(_ monitor: Any?) {
        if let monitor { monitors.append(monitor) }
    }

    private func handleFlags(_ event: NSEvent) {
        guard event.keyCode == hotkey.keyCode else {
            onOtherKey?(event.keyCode)
            return
        }
        let pressed = event.modifierFlags.rawValue & hotkey.modifierMask != 0
        if pressed, !isDown {
            isDown = true
            onPress?()
        } else if !pressed, isDown {
            isDown = false
            onRelease?()
        }
    }
}
