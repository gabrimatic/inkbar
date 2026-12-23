import AppKit
@preconcurrency import CoreFoundation
import CoreGraphics
import os

/// What the key tap must know to decide on a key without touching the main actor. The controller
/// copies it here whenever the bar, its card or its settings change; the tap reads the latest copy.
struct KeyGate: Equatable, Sendable {
    /// Goes up with every bar, so a bar that a key has closed stays closed for the keys right behind it.
    var session = 0
    var visible = false
    /// macOS or a menu of the card has the keyboard for a moment: every key is theirs.
    var suspended = false
    var cardOpen = false
    var feedbackOpen = false
    var numberKeys = false
    var actionCount = 0
    /// Rows in the open card that the number and arrow keys pick from.
    var rowCount = 0
    /// The open card has a text that Command-C copies.
    var cardHasText = false
    /// The key that types C in the current keyboard layout.
    var copyKey: Int64 = 8
    /// The user's own shortcut for the bar: never ours to act on here.
    var shortcut: KeyCombo?
}

/// What a key means to the bar. Decided on the tap's thread, carried out on the main thread.
enum KeyDecision: Equatable, Sendable {
    /// Not ours.
    case pass
    /// Typing: let it through to the app and close the bar.
    case dismissAndPass
    /// Escape: swallowed, closes the bar and any card.
    case close
    /// A number key for the bar's action at this zero-based index: swallowed.
    case action(Int)
    /// A number key for the open card's row at this zero-based index: swallowed.
    case row(Int)
    /// The arrow keys in a card with rows: swallowed, moves the highlight.
    case move(Int)
    /// Return in a card: swallowed, presses its main button or the highlighted row.
    case confirm
    /// Command-C in a card with a text: swallowed, copies that text.
    case copyCard
    /// The left arrow in a card: swallowed, one step back.
    case back
    /// Swallowed, and nothing happens: a number with nothing behind it.
    case ignore

    var swallows: Bool { self != .pass && self != .dismissAndPass }
    var closes: Bool { self == .close || self == .dismissAndPass }
}

enum KeyRouting {
    private static let escape: Int64 = 53, enter: Set<Int64> = [36, 76]
    private static let left: Int64 = 123, down: Int64 = 125, up: Int64 = 126

    /// Pure: the same answer for the same key and gate, on any thread. While the bar is visible, a
    /// digit that maps to an action or a card row is always swallowed, so it can never be typed
    /// into the document and replace the selection. So is Return while a card is open.
    static func decide(keyCode: Int64, modifiers: CGEventFlags, gate: KeyGate) -> KeyDecision {
        guard gate.visible, !gate.suspended else { return .pass }
        if let shortcut = gate.shortcut, Int64(shortcut.keyCode) == keyCode, shortcut.matches(modifiers) { return .pass }
        let held = modifiers.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        let plain = held.isEmpty
        // Command-Option-Escape is Force Quit, not ours.
        if keyCode == escape, held.isSubset(of: .maskShift) { return .close }
        if gate.numberKeys, plain, let digit = digit(forKeyCode: keyCode) {
            if !gate.cardOpen, !gate.feedbackOpen, digit <= min(9, gate.actionCount) { return .action(digit - 1) }
            if gate.cardOpen, digit <= gate.rowCount { return .row(digit - 1) }
            // While number keys are live a digit must never be typed over the selection.
            return .ignore
        }
        if gate.cardOpen {
            if plain, enter.contains(keyCode) { return .confirm }
            if held == .maskCommand, keyCode == gate.copyKey, gate.cardHasText { return .copyCard }
            if plain, gate.rowCount > 0, keyCode == up || keyCode == down { return .move(keyCode == up ? -1 : 1) }
            if plain, keyCode == left { return .back }
        }
        // Anything else is typing: let it through and get out of the way.
        return .dismissAndPass
    }

    /// Top-row and keypad digits by physical key, independent of layout.
    static func digit(forKeyCode code: Int64) -> Int? {
        let map: [Int64: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9,
                                 83: 1, 84: 2, 85: 3, 86: 4, 87: 5, 88: 6, 89: 7, 91: 8, 92: 9]
        return map[code]
    }
}

/// The tap itself: the Mach port, its run loop thread and everything the callback touches. It never
/// reads main-actor state, so a busy main thread cannot make the system switch the tap off, and a
/// key is swallowed or passed on the tap's own thread from the gate snapshot alone.
///
/// The thread holds the core until `shutdown()` stops its run loop. The callback's pointer to the
/// core is unretained, which is safe because the thread outlives every callback.
final class KeyTapCore: @unchecked Sendable {
    private struct State {
        var gate = KeyGate()
        var wanted = false
        /// The bar that a key has already closed. The main thread may not have caught up yet.
        var closedSession = -1
        /// Keys whose press was swallowed and that are still down. Their repeats and their release are
        /// swallowed too, also after the bar has gone, so no part of the key reaches the document.
        var held = Set<Int64>()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private(set) var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var loop: CFRunLoop?

    /// Set once, before `start()`. Each is called on the tap's thread.
    var onDecision: (@Sendable (KeyDecision, Int) -> Void)?
    var onRecovered: (@Sendable () -> Void)?
    var onFailed: (@Sendable () -> Void)?

    var isOn: Bool { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    var isWanted: Bool { state.withLock { $0.wanted } }
    var heldKeys: Set<Int64> { state.withLock { $0.held } }

    func setGate(_ gate: KeyGate) { state.withLock { $0.gate = gate } }
    func setWanted(_ wanted: Bool) { state.withLock { $0.wanted = wanted } }
    func forgetHeldKeys() { state.withLock { $0.held = [] } }

    /// Creates the port, switched off, and the thread whose run loop serves it. False when the
    /// system refuses the tap.
    func start() -> Bool {
        if port != nil { return true }
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let core = Unmanaged<KeyTapCore>.fromOpaque(refcon).takeUnretainedValue()
            return core.handle(type: type, event: event) ? nil : Unmanaged.passUnretained(event)
        }
        let events = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: events,
                                           callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        CGEvent.tapEnable(tap: port, enable: false)
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        self.port = port
        self.source = source
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let current = CFRunLoopGetCurrent()
            loop = current
            CFRunLoopAddSource(current, source, .commonModes)
            ready.signal()
            CFRunLoopRun()
            CFRunLoopRemoveSource(current, source, .commonModes)
        }
        thread.name = "\(AppFacts.bundleID).keytap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return true
    }

    func setEnabled(_ on: Bool) {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: on)
    }

    /// Switches the tap off for good and lets its thread end.
    func shutdown() {
        guard let port else { return }
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)
        if let loop { CFRunLoopStop(loop) }
        self.port = nil
    }

    /// Runs on the tap's thread. True to swallow the event.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system turned the tap off. Turn it on again at once, before anything else.
            guard let port, isWanted else { return false }
            CGEvent.tapEnable(tap: port, enable: true)
            if CGEvent.tapIsEnabled(tap: port) { onRecovered?() } else { onFailed?() }
            return false
        case .keyDown where !KeySynth.isOwn(event):
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let flags = event.flags
            let (decision, session) = state.withLock { state -> (KeyDecision, Int) in
                let gate = state.gate
                if isRepeat, state.held.contains(code) {
                    // Held arrow keys keep moving the highlight. Any other key held down counts once.
                    if gate.session != state.closedSession, case .move(let step) = KeyRouting.decide(keyCode: code, modifiers: flags, gate: gate) {
                        return (.move(step), gate.session)
                    }
                    return (.ignore, gate.session)
                }
                guard gate.session != state.closedSession else { return (.pass, gate.session) }
                let decision = KeyRouting.decide(keyCode: code, modifiers: flags, gate: gate)
                if decision.swallows { state.held.insert(code) } else { state.held.remove(code) }
                if decision.closes { state.closedSession = gate.session }
                return (decision, gate.session)
            }
            if decision != .pass, decision != .ignore { onDecision?(decision, session) }
            return decision.swallows
        case .keyUp where !KeySynth.isOwn(event):
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let (ours, done) = state.withLock { state -> (Bool, Bool) in
                let ours = state.held.remove(code) != nil
                return (ours, !state.wanted && state.held.isEmpty)
            }
            // The bar is gone and so is the last key it took.
            if done { setEnabled(false) }
            return ours
        default:
            return false
        }
    }
}

/// A keyboard event tap that exists only while the bar is visible, so number keys and
/// Escape reach the bar instead of the app, and any other key dismisses it. Disabled the
/// rest of the time: no keyboard event passes through Inkbar while the bar is hidden.
///
/// The tap runs on its own thread. Whether a key is swallowed is decided there from the gate
/// the controller last published with `update(_:)`; only the resulting decision hops to the
/// main thread, so a busy main thread delays the action and never lets a key leak.
@MainActor
final class KeyTap {
    /// Carries out a decision on the main thread, for the bar of this session.
    var handler: ((KeyDecision, Int) -> Void)?
    /// The tap had been switched off by the system and is on again.
    var onRecovered: (() -> Void)?
    /// The tap was switched off and could not be turned back on.
    var onFailed: (() -> Void)?
    private var core = KeyTapCore()

    init() { connect() }

    private func connect() {
        core.onDecision = { [weak self] decision, session in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handler?(decision, session) } }
        }
        core.onRecovered = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onRecovered?() } }
        }
        core.onFailed = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onFailed?() } }
        }
    }

    deinit { core.shutdown() }

    /// Publishes what the tap needs to decide on keys. Cheap; call it after every change.
    func update(_ gate: KeyGate) { core.setGate(gate) }

    /// Enables the tap, creating it on first use. Returns false when the system refuses it or it
    /// does not come on.
    func enable(_ gate: KeyGate) -> Bool {
        for attempt in 0..<2 {
            core.setGate(gate)
            if core.start() {
                core.setWanted(true)
                core.setEnabled(true)
                if core.isOn { return true }
            }
            // A tap made before the permission was taken away and given back never comes on again.
            guard attempt == 0 else { break }
            core.shutdown()
            core = KeyTapCore()
            connect()
        }
        core.setWanted(false)
        return false
    }

    /// Turns the tap back on if the system switched it off (the callback answers from its own
    /// thread, so this is a backstop for a switch-off that came with no key event to tell us).
    /// Cheap: one flag read.
    func ensureEnabled() {
        guard core.isWanted, core.port != nil, !core.isOn else { return }
        core.setEnabled(true)
        if core.isOn { onRecovered?() } else { onFailed?() }
    }

    /// The bar is gone. A key it took that is still held down keeps the tap on until its release, so the
    /// key's repeats never reach the document.
    func disable() {
        core.setWanted(false)
        if core.heldKeys.isEmpty { core.setEnabled(false) } else { releaseWhenUp() }
    }

    private func releaseWhenUp() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.core.isWanted, !self.core.heldKeys.isEmpty else { return }
                // The release went missing (secure input came on, for example): the keyboard knows.
                if self.core.heldKeys.contains(where: { CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0)) }) {
                    self.releaseWhenUp()
                } else {
                    self.core.forgetHeldKeys()
                    self.core.setEnabled(false)
                }
            }
        }
    }
}
