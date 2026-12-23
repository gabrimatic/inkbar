import AppKit
import Carbon

/// Synthetic Cmd+C and Cmd+V, sent only right after a user gesture.
@MainActor
enum KeySynth {
    /// Written on every event Inkbar sends, so its own key tap lets them pass and stays quiet.
    nonisolated static let mark: Int64 = 0x496E_6B62

    nonisolated static func isOwn(_ event: CGEvent) -> Bool { event.getIntegerValueField(.eventSourceUserData) == mark }

    /// The key code that types `character` in the current keyboard layout, so Cmd+C is
    /// still Cmd+C on Dvorak or AZERTY. Falls back to the ANSI position.
    static func keyCode(for character: Character, fallback: CGKeyCode) -> CGKeyCode {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return fallback }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let target = String(character).lowercased()
        return data.withUnsafeBytes { buffer -> CGKeyCode in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return fallback }
            for code in 0..<CGKeyCode(128) {
                var deadKeys: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
                if status == noErr, length > 0, String(utf16CodeUnits: chars, count: length).lowercased() == target {
                    return code
                }
            }
            return fallback
        }
    }

    /// Posts Cmd+<key> to the frontmost app. Returns false when events cannot be created.
    @discardableResult
    static func command(_ character: Character, fallback: CGKeyCode) -> Bool {
        let code = keyCode(for: character, fallback: fallback)
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
        // Only Command: a held Option or Shift from the gesture must not change the shortcut.
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.setIntegerValueField(.eventSourceUserData, value: mark)
        up.setIntegerValueField(.eventSourceUserData, value: mark)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// The key that types C in the current layout, looked up when the layout changes.
    static var copyKey: CGKeyCode {
        let layout = (TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()).flatMap { TISGetInputSourceProperty($0, kTISPropertyInputSourceID) }
            .map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
        if let known, known.layout == layout { return known.key }
        let key = keyCode(for: "c", fallback: CGKeyCode(kVK_ANSI_C))
        known = (layout, key)
        return key
    }
    private static var known: (layout: String, key: CGKeyCode)?

    static func copy() -> Bool { command("c", fallback: CGKeyCode(kVK_ANSI_C)) }
    static func paste() -> Bool { command("v", fallback: CGKeyCode(kVK_ANSI_V)) }
}

/// Reads a selection from apps that do not expose their text to Accessibility, by asking
/// the app to copy and then putting the clipboard back exactly as it was.
@MainActor
enum CopyFallback {
    private static let step: Duration = .milliseconds(40)
    /// How long the bar waits for the app to answer Cmd+C (about 0.4 s).
    private static let steps = 11
    /// How long a slower answer is still looked out for, only to undo it.
    private static let lateSteps = 30
    private static var running: Task<String?, Never>?

    /// The copied text, or nil. One at a time: a second selection waits for the first to be done with
    /// the clipboard.
    static func read() async -> String? {
        let earlier = running
        let task = Task { @MainActor () -> String? in
            _ = await earlier?.value
            return await copyAndGiveBack()
        }
        running = task
        return await task.value
    }

    /// The clipboard is given back in every case unless something else wrote to it meanwhile, in which
    /// case that newer content wins.
    private static func copyAndGiveBack() async -> String? {
        guard Clipboard.readsFreely, !IsSecureEventInputEnabled(), let (loan, turn) = ClipboardLoan.borrow() else { return nil }
        let pb = NSPasteboard.general
        let before = pb.changeCount
        let asked = Date()
        guard KeySynth.copy() else {
            loan.giveBack(turn)
            return nil
        }
        for _ in 0..<steps {
            try? await Task.sleep(for: step)
            if pb.changeCount != before { return await take(loan, turn) }
        }
        // No answer yet. A busy app can still copy seconds later, over what the user had there.
        Task { @MainActor in
            for _ in 0..<lateSteps where loan.isCurrent(turn) {
                try? await Task.sleep(for: .milliseconds(100))
                guard pb.changeCount != before else { continue }
                // A key or a click since then can mean the user copied something. That stays.
                if !userActed(since: asked) { loan.wrote() }
                break
            }
            loan.giveBack(turn)
        }
        return nil
    }

    /// Reads what the app copied. An app clears the clipboard first and writes a moment later.
    private static func take(_ loan: ClipboardLoan, _ turn: Int) async -> String? {
        let pb = NSPasteboard.general
        var text: String?
        for _ in 0..<4 {
            let types = pb.types ?? []
            // A file or image copy (Finder, a photo app) is not a text selection.
            if types.contains(.fileURL) { break }
            if let copied = pb.string(forType: .string) { text = copied; break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        loan.wrote()
        loan.giveBack(turn)
        return text
    }

    private static func userActed(since: Date) -> Bool {
        let ago = Date().timeIntervalSince(since) - 0.05
        return [CGEventType.keyDown, .leftMouseDown, .rightMouseDown].contains {
            CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < ago
        }
    }
}
