import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A key plus modifiers: the user's shortcut for the bar.
struct KeyCombo: Equatable, Sendable {
    let keyCode: UInt16
    /// Only Control, Option, Shift and Command, in `NSEvent.ModifierFlags` raw form.
    let modifiers: UInt

    static let relevant: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers.intersection(Self.relevant).rawValue
    }

    /// As settings store it.
    init?(stored: [Int]?) {
        guard let stored, stored.count == 2, let code = UInt16(exactly: stored[0]), let flags = UInt(exactly: stored[1]) else { return nil }
        self.init(keyCode: code, modifiers: NSEvent.ModifierFlags(rawValue: flags))
        guard problem == nil else { return nil }
    }

    var stored: [Int] { [Int(keyCode), Int(modifiers)] }
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    func matches(_ event: CGEventFlags) -> Bool {
        NSEvent.ModifierFlags(rawValue: UInt(event.rawValue)).intersection(Self.relevant) == flags
    }

    var carbonModifiers: UInt32 {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.shift) { result |= shiftKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        return UInt32(result)
    }

    /// One cap per key: "⌃", "⌥", "Space".
    var caps: [String] { Self.symbols(flags) + [Self.name(keyCode)] }

    static func symbols(_ flags: NSEvent.ModifierFlags) -> [String] {
        [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { flags.contains($0.0) }.map(\.1)
    }

    var spoken: String {
        let names: [(NSEvent.ModifierFlags, String)] = [(.control, "Control"), (.option, "Option"), (.shift, "Shift"), (.command, "Command")]
        return (names.filter { flags.contains($0.0) }.map(\.1) + [Self.name(keyCode)]).joined(separator: " ")
    }

    /// Why this cannot be a shortcut for the whole Mac, or nil when it can.
    var problem: String? {
        if Self.functionKeys.contains(Int(keyCode)) { return Self.usedByMacOS(self) ? "macOS uses this one. Try another." : nil }
        let strong = flags.intersection([.control, .option, .command])
        if strong.isEmpty { return "Add ⌃, ⌥ or ⌘, so typing still works." }
        if strong == .command { return "Apps use ⌘ with one key themselves. Add ⌃ or ⌥." }
        if strong == .option { return "⌥ with one key types a character. Add ⌃ or ⌘." }
        return Self.usedByMacOS(self) ? "macOS uses this one. Try another." : nil
    }

    /// The shortcuts that are on in System Settings > Keyboard, as macOS reports them.
    private static func usedByMacOS(_ combo: KeyCombo) -> Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return entries.contains { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true, let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return false }
            return code == Int(combo.keyCode) && UInt32(truncatingIfNeeded: modifiers) & UInt32(cmdKey | shiftKey | optionKey | controlKey) == combo.carbonModifiers
        }
    }

    private static let functionKeys: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
                                                 kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    private static let names: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_Delete: "⌫", kVK_Escape: "esc", kVK_ForwardDelete: "⌦",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20", kVK_ANSI_KeypadEnter: "⌤",
    ]

    /// The character the key types in the current keyboard layout, or its name.
    private static func name(_ code: UInt16) -> String {
        if let name = names[Int(code)] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buffer in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return "Key \(code)" }
            var deadKeys: UInt32 = 0, length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeys, 4, &length, &characters)
            let text = status == noErr ? String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .controlCharacters) : ""
            return text.isEmpty ? "Key \(code)" : text.uppercased()
        }
    }
}

/// The one shortcut Inkbar has, through Carbon's RegisterEventHotKey: no permission, and nothing runs
/// until the combination is pressed.
@MainActor
final class HotKey {
    static let shared = HotKey()
    var onPress: (() -> Void)?
    private var key: EventHotKeyRef?
    private var installed = false

    /// Registers the combination in place of the last one. Returns false when macOS refuses it.
    @discardableResult
    func set(_ combo: KeyCombo?) -> Bool {
        if let key { UnregisterEventHotKey(key) }
        key = nil
        guard let combo else { return true }
        install()
        let id = EventHotKeyID(signature: OSType(0x494E_4B42), id: 1)
        return RegisterEventHotKey(UInt32(combo.keyCode), combo.carbonModifiers, id, GetApplicationEventTarget(), 0, &key) == noErr
    }

    private func install() {
        guard !installed else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            // Carbon delivers hot keys on the main thread.
            MainActor.assumeIsolated { HotKey.shared.onPress?() }
            return noErr
        }, 1, &spec, nil, nil) == noErr
    }
}

/// Keys drawn as caps.
struct KeyCaps: View {
    let keys: [String]

    init(_ keys: [String]) { self.keys = keys }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(Look.text)
                    .padding(.horizontal, 7)
                    .frame(minWidth: 24, minHeight: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Look.fill))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Look.hairline, lineWidth: 1))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Records the shortcut: press the button, then the keys. Esc leaves it as it was.
struct ShortcutRecorder: View {
    private var settings = AppSettings.shared
    @State private var recording = false
    @State private var held: NSEvent.ModifierFlags = []
    @State private var problem: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 8) {
                if recording {
                    let symbols = KeyCombo.symbols(held)
                    if symbols.isEmpty { Text("Press the keys").foregroundStyle(Look.secondary) } else { KeyCaps(symbols) }
                    PillButton(title: "Cancel", action: stop)
                } else if let combo = settings.shortcut {
                    KeyCaps(combo.caps).accessibilityLabel(combo.spoken)
                    PillButton(title: "Change", action: start).accessibilityLabel("Change shortcut")
                    PillButton(title: "Remove") { settings.shortcut = nil }.accessibilityLabel("Remove shortcut")
                } else {
                    PillButton(title: "Record Shortcut", action: start)
                }
            }
            if let problem {
                Text(problem).font(Look.font(12)).foregroundStyle(Look.secondary).transition(.opacity)
            }
        }
        .animation(Look.settle, value: recording)
        .animation(Look.settle, value: problem)
        .onDisappear(perform: stop)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
    }

    private func start() {
        problem = nil
        held = []
        recording = true
        // The shortcut in use must not fire while its keys are pressed here.
        HotKey.shared.set(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            let flags = event.modifierFlags.intersection(KeyCombo.relevant)
            if event.type == .flagsChanged {
                held = flags
                return nil
            }
            if flags.isEmpty, Int(event.keyCode) == kVK_Escape {
                stop()
                return nil
            }
            let combo = KeyCombo(keyCode: event.keyCode, modifiers: flags)
            if let trouble = combo.problem {
                problem = trouble
            } else {
                problem = HotKey.shared.set(combo) ? nil : "Another app has this one. Try another."
                HotKey.shared.set(nil)
                if problem == nil {
                    settings.shortcut = combo
                    stop()
                }
            }
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        problem = nil
        HotKey.shared.set(settings.shortcut)
    }
}
