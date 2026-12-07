import AppKit
import ApplicationServices

/// Reads another app's focused text field through Accessibility, the same permission Voxlet pastes with.
/// Chromium-based apps (Electron apps such as Claude, Slack or Teams) only describe their text to assistive tools
/// that ask with AXManualAccessibility; that switch is turned on for the app being dictated into and put back when
/// Voxlet is done with it.
final class FieldReader: @unchecked Sendable {
    struct Reading {
        let text: String
        /// The selection or caret, in UTF-16 offsets as Accessibility reports it.
        let selection: NSRange?
    }

    /// Longer fields (whole documents) aren't followed.
    static let maximumLength = 40_000
    private static let manualAccessibility = "AXManualAccessibility" as CFString

    let pid: pid_t
    private let app: AXUIElement
    private var turnedOnWebAccess = false
    private let lock = NSLock()

    init(pid: pid_t) {
        self.pid = pid
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
    }

    /// Asks a Chromium/Electron app to build its accessibility tree. Other apps don't know the attribute and ignore
    /// it. Returns true when this call turned it on (the app then needs a moment to build the tree).
    @discardableResult
    func enableWebAccess() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !turnedOnWebAccess else { return false }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, Self.manualAccessibility, &value) == .success,
           (value as? NSNumber)?.boolValue == true {
            return false // already on (VoiceOver or another tool): leave it as it is
        }
        turnedOnWebAccess = AXUIElementSetAttributeValue(app, Self.manualAccessibility, kCFBooleanTrue) == .success
        return turnedOnWebAccess
    }

    /// Puts the switch back if `enableWebAccess` turned it on.
    func restoreWebAccess() {
        lock.lock(); defer { lock.unlock() }
        guard turnedOnWebAccess else { return }
        turnedOnWebAccess = false
        AXUIElementSetAttributeValue(app, Self.manualAccessibility, kCFBooleanFalse)
    }

    var webAccessIsOn: Bool {
        lock.lock(); defer { lock.unlock() }
        return turnedOnWebAccess
    }

    /// Whether the app answers to AXManualAccessibility at all (for the probe; changes nothing).
    var knowsWebAccess: Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(app, Self.manualAccessibility, &value) == .success
    }

    func focusedElement() -> AXUIElement? {
        guard let element = Self.element(app, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.3)
        return element
    }

    /// Whether this app is the one the user is typing in.
    func isFrontmost() -> Bool {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        guard let focused = Self.element(system, kAXFocusedApplicationAttribute) else { return true }
        var focusedPID: pid_t = 0
        AXUIElementGetPid(focused, &focusedPID)
        return focusedPID == pid
    }

    func isSecure(_ element: AXUIElement) -> Bool {
        Self.string(element, kAXSubroleAttribute) == kAXSecureTextFieldSubrole as String
            || Self.string(element, kAXRoleAttribute) == "AXSecureTextField"
    }

    func role(of element: AXUIElement) -> String {
        Self.string(element, kAXRoleAttribute) ?? "?"
    }

    /// The field's whole text and caret, or nil when the app doesn't tell.
    func read(_ element: AXUIElement) -> Reading? {
        var text: String?
        if let count = Self.integer(element, kAXNumberOfCharactersAttribute), (0...Self.maximumLength).contains(count) {
            text = count == 0 ? "" : Self.string(element, forRange: NSRange(location: 0, length: count))
        }
        if text == nil || text?.isEmpty == true, let value = Self.string(element, kAXValueAttribute) {
            text = value
        }
        guard let text, text.utf16.count <= Self.maximumLength else { return nil }
        return Reading(text: text, selection: Self.range(element, kAXSelectedTextRangeAttribute))
    }

    /// The selected text in the focused field, when the app reports it.
    func selectedText() -> String? {
        guard let element = focusedElement(), !isSecure(element) else { return nil }
        return Self.string(element, kAXSelectedTextAttribute)
    }

    // MARK: Accessibility helpers

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        guard let values = value(element, attribute) as? [AnyObject] else { return [] }
        return values.compactMap { CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil }
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func integer(_ element: AXUIElement, _ attribute: String) -> Int? {
        (value(element, attribute) as? NSNumber)?.intValue
    }

    private static func range(_ element: AXUIElement, _ attribute: String) -> NSRange? {
        guard let value = value(element, attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range) else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func string(_ element: AXUIElement, forRange range: NSRange) -> String? {
        var cfRange = CFRange(location: range.location, length: range.length)
        guard let parameter = AXValueCreate(.cfRange, &cfRange) else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value) == .success else { return nil }
        return value as? String
    }
}

/// Follows one pasted dictation in its text field until the user moves on (another field or app, the message is sent,
/// the next dictation starts, or a minute passes), keeping the latest version of the pasted part. Reads happen on its
/// own queue, so a slow app never holds up Voxlet.
final class EditWatch: @unchecked Sendable {
    enum Failure: String {
        case noField, secure, unreadable, notFound
    }

    static let duration: TimeInterval = 60
    static let interval: TimeInterval = 0.5
    private static let anchorLength = 12

    let inserted: String
    let reader: FieldReader
    private let followFocus: Bool
    private let queue = DispatchQueue(label: "Voxlet.EditWatch")
    private var timer: DispatchSourceTimer?
    private var element: AXUIElement?
    private var beforeAnchor = ""
    private var afterAnchor = ""
    private var latest: String?
    private var started = Date()
    private var finished = false
    private var onFinish: ((String?, Failure?) -> Void)?
    private var callbackQueue = DispatchQueue.main

    /// `element` and `followFocus: false` are for the self-test, where the field isn't in the frontmost app.
    init(inserted: String, reader: FieldReader, element: AXUIElement? = nil, followFocus: Bool = true) {
        self.inserted = inserted
        self.reader = reader
        self.element = element
        self.followFocus = followFocus
    }

    /// Starts once the paste has landed; `onFinish` gets the final pasted part (or why it couldn't be followed) on
    /// `callbackQueue`.
    func start(after delay: TimeInterval = 0.4, callbackQueue: DispatchQueue = .main, onFinish: @escaping (String?, Failure?) -> Void) {
        queue.async { [self] in
            self.onFinish = onFinish
            self.callbackQueue = callbackQueue
            started = Date()
        }
        attach(attempt: 0, after: delay)
    }

    /// Ends now with what has been seen so far.
    func finish() {
        queue.async { [self] in end() }
    }

    private func attach(attempt: Int, after delay: TimeInterval) {
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            guard !finished else { return }
            guard let element = element ?? reader.focusedElement() else {
                // Electron apps may still be building their tree right after the switch was turned on.
                return attempt < 3 ? attach(attempt: attempt + 1, after: 0.4) : end(.noField)
            }
            if reader.isSecure(element) { return end(.secure) }
            guard let reading = reader.read(element) else {
                return attempt < 3 ? attach(attempt: attempt + 1, after: 0.4) : end(.unreadable)
            }
            guard let region = Self.pastedRegion(of: inserted, in: reading) else {
                // Some apps take a moment to show a paste.
                return attempt < 3 ? attach(attempt: attempt + 1, after: 0.4) : end(.notFound)
            }
            self.element = element
            let text = reading.text
            beforeAnchor = String(text[..<region.lowerBound].suffix(Self.anchorLength))
            afterAnchor = String(text[region.upperBound...].prefix(Self.anchorLength))
            latest = String(text[region])
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval)
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
        }
    }

    private func poll() {
        guard !finished, let element else { return }
        if Date().timeIntervalSince(started) > Self.duration { return end() }
        if followFocus {
            guard reader.isFrontmost(), let focused = reader.focusedElement(), CFEqual(focused, element) else { return end() }
        }
        guard let reading = reader.read(element) else { return end() }
        // An empty field after a chat message was sent: the last reading is the final text.
        if reading.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return end() }
        if let region = locate(in: reading.text) {
            latest = String(reading.text[region])
        }
    }

    private func end(_ failure: Failure? = nil) {
        guard !finished else { return }
        finished = true
        timer?.cancel()
        timer = nil
        let corrected = failure == nil ? latest : nil
        let callback = onFinish
        onFinish = nil
        callbackQueue.async { callback?(corrected, failure) }
    }

    /// Where the dictation landed: just before the caret if that matches, else its only (or last) occurrence.
    static func pastedRegion(of inserted: String, in reading: FieldReader.Reading) -> Range<String.Index>? {
        let text = reading.text
        let wanted = comparable(inserted)
        if let selection = reading.selection {
            let end = selection.location
            let start = end - inserted.utf16.count
            if start >= 0, end <= text.utf16.count {
                let lower = String.Index(utf16Offset: start, in: text)
                let upper = String.Index(utf16Offset: end, in: text)
                if comparable(String(text[lower..<upper])) == wanted { return lower..<upper }
            }
        }
        let found = text.ranges(of: inserted)
        if found.count <= 1 { return found.first }
        if let caret = reading.selection?.location {
            return found.min { abs($0.upperBound.utf16Offset(in: text) - caret) < abs($1.upperBound.utf16Offset(in: text) - caret) }
        }
        return found.last
    }

    /// The pasted part in a later reading: between the text that was just before it and the text just after it.
    private func locate(in text: String) -> Range<String.Index>? {
        var lower = text.startIndex
        if !beforeAnchor.isEmpty {
            let found = text.ranges(of: beforeAnchor)
            guard found.count == 1 else { return nil }
            lower = found[0].upperBound
        }
        var upper = text.endIndex
        if !afterAnchor.isEmpty {
            guard let found = text[lower...].firstRange(of: afterAnchor) else { return nil }
            upper = found.lowerBound
        }
        return lower..<upper
    }

    private static func comparable(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\r", with: "")
    }
}
