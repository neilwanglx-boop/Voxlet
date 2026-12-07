import AppKit
import Carbon.HIToolbox

/// Types text into whatever app has focus by pasting it, then puts the old clipboard back.
@MainActor
enum TextInserter {
    /// Returns false when Accessibility isn't granted; the text is then left on the clipboard.
    static func insert(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        guard AXIsProcessTrusted() else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            return false
        }

        let saved = snapshot(of: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        // Ask clipboard managers not to record this temporary entry.
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let changeCount = pasteboard.changeCount

        postCommand(kVK_ANSI_V)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            // Leave the clipboard alone if the user copied something in the meantime.
            guard pasteboard.changeCount == changeCount else { return }
            restore(saved, to: pasteboard)
        }
        return true
    }

    /// The text selected in the frontmost app, copied with ⌘C; the clipboard is put back afterwards. Waits for the
    /// shortcut's own modifier keys to be let go first, so the app sees a plain ⌘C.
    static func copySelection() async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        for _ in 0..<20 where !CGEventSource.flagsState(.hidSystemState).intersection([.maskControl, .maskAlternate, .maskShift]).isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let pasteboard = NSPasteboard.general
        let saved = snapshot(of: pasteboard)
        let changeCount = pasteboard.changeCount
        postCommand(kVK_ANSI_C)
        try? await Task.sleep(for: .milliseconds(250))
        guard pasteboard.changeCount != changeCount else { return nil }
        let text = pasteboard.string(forType: .string)
        restore(saved, to: pasteboard)
        return text
    }

    private static func postCommand(_ virtualKey: Int) {
        let source = CGEventSource(stateID: .hidSystemState)
        let key = CGKeyCode(virtualKey)
        let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    /// Captures pasteboard items up to a 10 MB budget (skipping single blobs > 5 MB) so huge screenshots don't stall typing.
    private static func snapshot(of pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        let maxItemBytes = 5 * 1024 * 1024
        let maxTotalBytes = 10 * 1024 * 1024
        var totalBytes = 0
        return (pasteboard.pasteboardItems ?? []).compactMap { item in
            let prioritized = item.types.sorted { lhs, rhs in
                let lp = lhs == .string || lhs == .URL ? 0 : 1
                let rp = rhs == .string || rhs == .URL ? 0 : 1
                return lp < rp
            }
            var entries: [(NSPasteboard.PasteboardType, Data)] = []
            for type in prioritized {
                guard let data = item.data(forType: type),
                      data.count <= maxItemBytes,
                      totalBytes + data.count <= maxTotalBytes else { continue }
                totalBytes += data.count
                entries.append((type, data))
            }
            return entries.isEmpty ? nil : entries
        }
    }

    private static func restore(_ saved: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !saved.isEmpty else { return }
        let items = saved.map { entries -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entries { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(items)
    }
}
