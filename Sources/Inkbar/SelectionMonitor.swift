import AppKit
import ApplicationServices
import Carbon

/// One selection, ready for the bar.
struct SelectionContext {
    let text: String
    let analysis: TextAnalysis
    let pid: pid_t
    let bundleID: String?
    /// The field the text came from, for Replace and Paste Clean. Nil after the copy fallback
    /// when the app exposes nothing.
    let element: AXUIElement?
    /// Where the selection is in that field, when the app says.
    var range: CFRange?
    let editable: Bool
    /// What the bar points at, in Cocoa coordinates.
    let anchor: Placement.Anchor
    /// Part of a multi-click: the bar that the earlier click of the chain opened is still up, and
    /// this selection replaces it in place instead of popping a second bar.
    var continuesClick = false
}

/// Watches for finished selections in the frontmost app, event-driven only: an
/// Accessibility observer on that app plus global mouse monitors. Nothing polls.
@MainActor
final class SelectionMonitor {
    enum Gesture {
        case mouse(down: CGPoint, up: CGPoint, modifiers: NSEvent.ModifierFlags)
        case keyboard(modifiers: NSEvent.ModifierFlags)
    }

    /// What asking for the bar by name came to.
    enum Outcome: Equatable {
        case shown
        case needsAccess, paused, offInThisApp, secure, nothingSelected
    }

    private let log = AppFacts.log("selection")
    private let settings: AppSettings
    /// Called with a selection to show.
    var onSelection: ((SelectionContext) -> Void)?
    var onDismiss: (() -> Void)?
    /// The app whose selection the bar is showing for, or nil while there is no bar.
    var shownFor: () -> pid_t? = { nil }

    private var observer: AXObserver?
    private var observedPID: pid_t = 0
    /// The observed app has said at least once that its selection changed, so its silence means something.
    private var heard = false
    private var mouseMonitor: Any?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var lockToken: NSObjectProtocol?
    /// Tells when the app the bar is showing for quits. macOS posts nothing for an app without a Dock icon.
    private var exitWatch: DispatchSourceProcess?
    private var generation = 0
    private var keyboardWork: DispatchWorkItem?
    /// A third click began while the double-click's bar was up. The bar stays until the line it
    /// selects arrives (and replaces it in place) or turns out to show nothing.
    private var holdingBar = false

    /// The mouse button going down: where, on which window, and what happened to the selection since.
    private struct Press {
        var point = CGPoint.zero
        var window: CGWindowID = 0
        /// In window server coordinates (top-left origin).
        var frame = CGRect.zero
        var owner: pid_t = 0
        /// The app under the pointer was being observed when the button went down.
        var observed = false
        /// It said its selection changed after that.
        var changed = false
    }
    private var press = Press()

    /// A mouse selection still waiting for its app to publish the selection.
    private struct Pending {
        let gesture: Gesture
        let generation: Int
        /// Index of the attempt the next timer will run.
        var next: Int
        let startedAt: Date
    }
    private var pending: Pending?
    /// The last selection that got a bar, to know an older one when it is read again.
    private var last: (pid: pid_t, text: String, at: Date)?
    /// When a key that types was last seen down with Shift.
    private var typedAt = Date.distantPast
    /// The app that last came forward, whether or not an observer could be attached to it.
    private var frontPID: pid_t = 0
    private(set) var running = false
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private static let electronApps = NSCache<NSString, NSNumber>()

    /// Mouse travel that counts as a drag, in points.
    static let dragThreshold: CGFloat = 4
    /// Wait after mouse-up so the app has updated its selection.
    static let mouseSettle: TimeInterval = 0.06
    /// Gaps between further reads when the app has not published the selection yet (about
    /// 1.1 s in all). An AX selection notification cuts the wait short.
    static let retryGaps: [TimeInterval] = [0.1, 0.18, 0.3, 0.5]
    /// An app that comes forward this soon after a selection was released is the app the
    /// click went to, not an app switch.
    static let activationGrace: TimeInterval = 0.5
    /// Wait after the last keyboard selection change.
    static let keyboardSettle: TimeInterval = 0.35
    /// An app that was still starting is asked again for its notifications after these waits.
    static let observeRetries: [TimeInterval] = [0.4, 1.2, 3]

    init(settings: AppSettings) {
        self.settings = settings
    }

    private var frontmost: (pid: pid_t, bundleID: String?)? {
        NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.bundleIdentifier) }
    }

    func start() {
        guard !running else { return }
        running = true
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated { self?.frontmostChanged(pid: pid) }
        })
        // Displays added, removed or rearranged mid-show: the anchor may now be somewhere else.
        workspaceTokens.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissAll() }
        })
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismissAll() }
            })
        }
        // Locking the screen puts no app to sleep and switches no user.
        lockToken = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissAll() }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let type = event.type
            let location = NSEvent.mouseLocation
            let clicks = event.clickCount
            let modifiers = event.modifierFlags
            MainActor.assumeIsolated { self?.mouse(type: type, at: location, clicks: clicks, modifiers: modifiers) }
        }
        frontmostChanged(pid: frontmost?.pid)
    }

    func stop() {
        guard running else { return }
        running = false
        frontPID = 0
        last = nil
        cancelPending()
        detach()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        if let lockToken { DistributedNotificationCenter.default().removeObserver(lockToken) }
        lockToken = nil
        exitWatch?.cancel()
        exitWatch = nil
        // Tokens come from the workspace centre and the default one; removing from the wrong one is a no-op.
        workspaceTokens.forEach {
            NSWorkspace.shared.notificationCenter.removeObserver($0)
            NotificationCenter.default.removeObserver($0)
        }
        workspaceTokens.removeAll()
    }

    private func dismissAll() {
        cancelPending()
        onDismiss?()
    }

    private func cancelPending() {
        holdingBar = false
        generation += 1
        pending = nil
        keyboardWork?.cancel()
        keyboardWork = nil
    }

    // MARK: Frontmost app

    private func frontmostChanged(pid: pid_t?) {
        // Inkbar itself becomes active for its own windows and the translation download prompt; the bar
        // and the observed app stay as they are.
        guard pid != ownPID else { return }
        // The app we already watch coming forward again changes nothing. Cancelling here would
        // drop a selection that was just released in a window the click had to activate first.
        if let pid, pid == frontPID { return }
        frontPID = pid ?? 0
        // The app behind the bar on screen came forward: the click that selected the text did that.
        if let pid, pid == shownFor() {
            attach(pid: pid)
            return
        }
        // A click into another app's inactive window activates it a moment after the mouse-up.
        // That selection belongs to the new app: read it there instead of dropping it.
        var replay: Gesture?
        if let p = pending, Date().timeIntervalSince(p.startedAt) < Self.activationGrace { replay = p.gesture }
        dismissAll()
        detach()
        guard let pid else { return }
        attach(pid: pid)
        if let replay { schedule(replay, after: Self.mouseSettle) }
    }

    private func attach(pid: pid_t) {
        guard pid != observedPID || observer == nil else { return }
        detach()
        if Self.isElectron(pid: pid) { AXText.enableManualAccessibility(pid: pid) }
        var newObserver: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let monitor = Unmanaged<SelectionMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.selectionChanged() }
        }
        guard AXObserverCreate(pid, callback, &newObserver) == .success, let newObserver else {
            log.info("no AX observer for pid \(pid, privacy: .public)")
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
        observer = newObserver
        observedPID = pid
        listen(to: pid, attempt: 0)
    }

    /// Asks the app for its selection notifications. One that is still starting does not answer yet, and
    /// without them Shift and the arrow keys would show nothing there until the next app switch.
    private func listen(to pid: pid_t, attempt: Int) {
        guard let observer, observedPID == pid else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let result = AXObserverAddNotification(observer, AXText.application(pid), kAXSelectedTextChangedNotification as CFString, refcon)
        guard result != .success, result != .notificationAlreadyRegistered else { return }
        guard AXText.isTransient(result), Self.observeRetries.indices.contains(attempt) else {
            log.info("selection notifications unavailable for pid \(pid, privacy: .public): \(result.rawValue, privacy: .public)")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.observeRetries[attempt]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.observedPID == pid else { return }
                if Self.isElectron(pid: pid) { AXText.enableManualAccessibility(pid: pid) }
                self.listen(to: pid, attempt: attempt + 1)
            }
        }
    }

    /// Follows one app until it ends or another one takes its place. The kernel tells, so nothing asks.
    private func watchExit(of pid: pid_t) {
        guard exitWatch?.handle != UInt(pid) else { return }
        exitWatch?.cancel()
        let watch = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        watch.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.exitWatch?.cancel()
                self.exitWatch = nil
                if pid == self.observedPID { self.detach() }
                if pid == self.shownFor() { self.dismissAll() }
            }
        }
        watch.activate()
        exitWatch = watch
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedPID = 0
        heard = false
    }

    private static func isElectron(pid: pid_t) -> Bool {
        guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL else { return false }
        let key = url.path as NSString
        if let cached = electronApps.object(forKey: key) { return cached.boolValue }
        let framework = url.appendingPathComponent("Contents/Frameworks/Electron Framework.framework")
        let result = FileManager.default.fileExists(atPath: framework.path)
        electronApps.setObject(NSNumber(value: result), forKey: key)
        return result
    }

    // MARK: Gestures

    private func mouse(type: NSEvent.EventType, at point: CGPoint, clicks: Int, modifiers: NSEvent.ModifierFlags) {
        switch type {
        case .leftMouseDown:
            cancelPending()
            press = pressed(at: point)
            if shownFor() != nil {
                // Click three of a triple-click: keep the double-click's bar, the line's bar replaces it.
                if clicks >= 3 { holdingBar = true } else { onDismiss?() }
            }
        case .leftMouseUp:
            let distance = hypot(point.x - press.point.x, point.y - press.point.y)
            let isSelection = distance >= Self.dragThreshold || clicks >= 2 || (clicks == 1 && modifiers.contains(.shift))
            guard isSelection else { return }
            schedule(.mouse(down: press.point, up: point, modifiers: modifiers), after: Self.mouseSettle)
        default:
            dismissAll()
        }
    }

    private func pressed(at point: CGPoint) -> Press {
        var press = Press(point: point)
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        guard number > 0, let window = Self.window(CGWindowID(number)) else { return press }
        press.window = CGWindowID(number)
        press.frame = window.frame
        press.owner = window.owner
        press.observed = window.owner == observedPID
        return press
    }

    /// A window's frame and app as the window server has them. Needs no permission.
    private static func window(_ id: CGWindowID) -> (frame: CGRect, owner: pid_t)? {
        guard let entry = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let raw = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: raw),
              let owner = entry[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        return (frame, owner)
    }

    /// AX says the selection changed. Mouse selections are handled at mouse-up; this path
    /// catches keyboard selections (Shift with arrows), debounced until the keys rest.
    private func selectionChanged() {
        heard = true
        press.changed = true
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        // A mouse selection is waiting for exactly this: read it now instead of at the next timer.
        if let p = pending {
            evaluate(p.gesture, generation: p.generation, attempt: p.next, fromNotification: true)
            return
        }
        let modifiers = NSEvent.modifierFlags
        // Other changes (typing, Cmd+A, an app settling after a click) are ignored: any key
        // already dismisses the bar through the key tap, and a late notification after a
        // mouse selection must not close the bar it just opened.
        guard modifiers.contains(.shift) else { return }
        // The end of a Shift-click, told after its bar is already up.
        if let last, last.pid == observedPID, shownFor() == last.pid, Date().timeIntervalSince(last.at) < 0.5 { return }
        // A capital letter that completes itself, or Shift-Tab into a field, selects text nobody chose.
        if !modifiers.contains(.control), Self.typingKeyIsDown { typedAt = Date() }
        guard Date().timeIntervalSince(typedAt) > 0.5 else {
            keyboardWork?.cancel()
            return
        }
        if shownFor() != nil { onDismiss?() }
        keyboardWork?.cancel()
        generation += 1
        let gen = generation
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, gen == self.generation else { return }
                self.evaluate(.keyboard(modifiers: NSEvent.modifierFlags.union(modifiers)), generation: gen)
            }
        }
        keyboardWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.keyboardSettle, execute: work)
    }

    /// Keys that type or move the focus, as opposed to the modifiers and the keys that move a selection.
    private static let typingKeys: [CGKeyCode] = {
        let others: Set<Int> = [kVK_RightCommand, kVK_Command, kVK_Shift, kVK_CapsLock, kVK_Option, kVK_Control, kVK_RightShift, kVK_RightOption,
                                kVK_RightControl, kVK_Function, kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown,
                                kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
        return (0..<128).filter { !others.contains($0) }.map { CGKeyCode($0) }
    }()

    /// Looked at only when a selection changed with Shift down. No key event is read for it.
    private static var typingKeyIsDown: Bool {
        typingKeys.contains { CGEventSource.keyState(.combinedSessionState, key: $0) }
    }

    private func schedule(_ gesture: Gesture, after delay: TimeInterval) {
        generation += 1
        let gen = generation
        pending = Pending(gesture: gesture, generation: gen, next: 0, startedAt: Date())
        arm(generation: gen, attempt: 0, after: delay)
    }

    /// Runs attempt `attempt` after `delay`, unless something newer happened or a
    /// notification already ran it.
    private func arm(generation gen: Int, attempt: Int, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, gen == self.generation, let p = self.pending, p.generation == gen, p.next == attempt else { return }
                self.evaluate(p.gesture, generation: gen, attempt: attempt, fromNotification: false)
            }
        }
    }

    // MARK: Decision

    /// Every reason not to show, checked before any text is read. Nil means go ahead.
    private func skipReason(for app: (pid: pid_t, bundleID: String?), modifiers: NSEvent.ModifierFlags) -> String? {
        if settings.isPaused { return "paused" }
        if AccessibilityTrust.answer != .allowed { return "no access to every app" }
        if IsSecureEventInputEnabled() { return "secure input is on" }
        if app.pid == ownPID { return "own app" }
        let rule = settings.rule(for: app.bundleID)
        if rule == .never { return "app rule: never" }
        if rule == .modifierOnly || settings.trigger == .modifier, !modifiers.contains(settings.triggerKey.flag) { return "key not held" }
        return nil
    }

    /// Reads the selection for one gesture and shows the bar, or waits for the app to publish
    /// it: a drag can end before the app has updated its selection, so an empty read after a
    /// mouse selection is retried a few times (and at once when Accessibility says the
    /// selection changed) instead of being taken as "nothing selected".
    private func evaluate(_ gesture: Gesture, generation gen: Int, attempt: Int = 0, fromNotification: Bool = false) {
        guard gen == generation else { return }
        guard let app = target(for: gesture) else { stopWaiting(gen, "no frontmost app"); return }
        let pid = app.pid
        let modifiers: NSEvent.ModifierFlags
        switch gesture {
        case .mouse(_, _, let m): modifiers = m
        case .keyboard(let m): modifiers = m
        }
        if let skip = skipReason(for: app, modifiers: modifiers) { stopWaiting(gen, skip); return }
        // Dragging a window, or its edge, selects nothing, whatever is still selected inside it.
        if case .mouse = gesture, press.window != 0, Self.window(press.window)?.frame != press.frame {
            stopWaiting(gen, "the window moved")
            return
        }
        attach(pid: pid)

        let read = AXText.read(pid: pid)
        switch read {
        case .selection(let selection) where isFresh(selection, pid: pid, gesture: gesture):
            stopWaiting(gen, "shown after \(attempt + 1) read(s)", shown: true)
            deliver(text: selection.text, pid: pid, bundleID: app.bundleID, element: selection.element, range: selection.range,
                    editable: selection.editable, bounds: selection.bounds, gesture: gesture)
        case .blocked:
            stopWaiting(gen, "password field")
        case .selection, .empty, .noFocus, .busy:
            // A notification-driven read that finds nothing leaves the timers to carry on.
            if fromNotification { return }
            guard case .mouse = gesture, attempt < Self.retryGaps.count else {
                switch read {
                case .busy: stopWaiting(gen, "app did not answer after \(attempt + 1) read(s)")
                case .selection: stopWaiting(gen, "the selection is an older one")
                default: stopWaiting(gen, "nothing selected after \(attempt + 1) read(s)")
                }
                return
            }
            pending?.next = attempt + 1
            arm(generation: gen, attempt: attempt + 1, after: Self.retryGaps[attempt])
        case .opaque:
            stopWaiting(gen, "app does not expose its selection", shown: holdingBar)
            // No text from Accessibility. Only a real mouse selection may fall back to Cmd+C.
            guard case .mouse(let down, _, _) = gesture else { return }
            let hit = AXText.element(at: down)
            readByCopying(app, generation: gen, gesture: gesture, focused: AXText.focusedElement(pid: pid),
                          hit: hit.flatMap(AXText.roles), hitAncestors: hit.map { AXText.ancestorRoles(of: $0) } ?? [])
        }
    }

    /// Whether this mouse gesture made this selection. Text can still be selected from earlier while the
    /// mouse drags a slider, a scroll bar or a canvas, and that must not bring the bar back up.
    private func isFresh(_ selection: AXSelection, pid: pid_t, gesture: Gesture) -> Bool {
        guard case .mouse(let down, let up, _) = gesture, press.window != 0, !press.changed else { return true }
        if let hit = AXText.element(at: down), let role = AXText.string(hit, kAXRoleAttribute), Self.controlRoles.contains(role) { return false }
        // The app tells when its selection changes, and it did not.
        let silent = press.observed && heard
        let known = last.map { $0.pid == pid && $0.text == selection.text } ?? false
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        switch selection.bounds {
        case .whole(let ax):
            let rect = Placement.cocoaRect(fromAX: ax, primaryHeight: primaryHeight)
            // An app that reports a place outside its own window is guessing.
            guard Placement.cocoaRect(fromAX: press.frame, primaryHeight: primaryHeight).intersects(rect) else { return !silent && !known }
            let path = CGRect(x: min(down.x, up.x), y: min(down.y, up.y), width: abs(up.x - down.x), height: abs(up.y - down.y))
            return path.insetBy(dx: -40, dy: -24).intersects(rect)
        case .ends:
            return !known
        case nil:
            return !silent && !known
        }
    }

    /// The app a gesture belongs to: for a mouse selection the app whose window the button went down on
    /// (a click can land in a window that never came to the front), otherwise the frontmost app.
    /// Inkbar's own windows never count as the target.
    private func target(for gesture: Gesture) -> (pid: pid_t, bundleID: String?)? {
        if case .mouse = gesture, press.owner > 0, press.owner != ownPID,
           let app = NSRunningApplication(processIdentifier: press.owner), app.activationPolicy != .prohibited {
            return (press.owner, app.bundleIdentifier)
        }
        return frontmost
    }

    /// Ends the wait for this gesture and says why, without any selected text.
    private func stopWaiting(_ gen: Int, _ reason: String, shown: Bool = false) {
        if pending?.generation == gen { pending = nil }
        log.info("selection ended: \(reason, privacy: .public)")
        // A selection in a window that is not in front borrowed the observer. The front app gets it back.
        if frontPID > 0, observedPID != frontPID { attach(pid: frontPID) }
        releaseHeldBar(unless: shown)
    }

    /// The bar kept for a triple-click goes when the new selection will not replace it.
    private func releaseHeldBar(unless shown: Bool = false) {
        guard holdingBar, !shown else { return }
        holdingBar = false
        onDismiss?()
    }

    // MARK: Asked by name

    /// Shows the bar for whatever is selected in the frontmost app right now, as asked from the menu, the
    /// keyboard shortcut, Shortcuts, Siri or Spotlight. Same safety rules, no gesture needed, so it also
    /// works after Command-A and Find.
    func presentCurrentSelection() async -> Outcome {
        guard AccessibilityTrust.answer == .allowed else { return .needsAccess }
        guard !settings.isPaused else { return .paused }
        guard let app = frontmost, app.pid != ownPID else { return .nothingSelected }
        guard settings.rule(for: app.bundleID) != .never else { return .offInThisApp }
        guard !IsSecureEventInputEnabled() else { return .secure }
        cancelPending()
        switch AXText.read(pid: app.pid) {
        case .selection(let selection):
            deliver(text: selection.text, pid: app.pid, bundleID: app.bundleID, element: selection.element, range: selection.range,
                    editable: selection.editable, bounds: selection.bounds, gesture: .keyboard(modifiers: []))
            return .shown
        case .blocked: return .secure
        case .empty, .noFocus, .busy: return .nothingSelected
        case .opaque:
            guard settings.copyFallback, app.bundleID != "com.apple.finder", let focused = AXText.focusedElement(pid: app.pid),
                  let role = AXText.roles(focused)?.role, Self.textRoles.contains(role), !AXText.isSecure(focused) else { return .nothingSelected }
            let editable = AXText.isEditable(focused), gen = generation
            guard let text = await CopyFallback.read(), gen == generation, frontmost?.pid == app.pid,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .nothingSelected }
            deliver(text: text, pid: app.pid, bundleID: app.bundleID, element: editable ? focused : nil, range: nil, editable: editable,
                    bounds: nil, gesture: .keyboard(modifiers: []))
            return .shown
        }
    }

    // MARK: Apps that hide their text

    /// Asks the app to copy, reads the text and puts the clipboard back. Every reason to refuse is
    /// checked first.
    private func readByCopying(_ app: (pid: pid_t, bundleID: String?), generation gen: Int, gesture: Gesture, focused: AXUIElement?,
                               hit: (role: String, subrole: String)?, hitAncestors: [String]) {
        // Cmd+C goes to the frontmost app: never send it while the selection is in another one.
        guard settings.copyFallback, app.bundleID != "com.apple.finder", frontmost?.pid == app.pid,
              Self.fallbackAllowed(secureInput: IsSecureEventInputEnabled(), focus: focused.flatMap(AXText.roles), hit: hit, hitAncestors: hitAncestors) else {
            log.info("copy fallback refused")
            releaseHeldBar()
            return
        }
        let editable = focused.map(AXText.isEditable) ?? false
        Task { @MainActor [weak self] in
            let text = await CopyFallback.read()
            guard let self, gen == self.generation else { return }
            guard let text, self.frontmost?.pid == app.pid else { return self.releaseHeldBar() }
            self.deliver(text: text, pid: app.pid, bundleID: app.bundleID, element: editable ? focused : nil, range: nil,
                         editable: editable, bounds: nil, gesture: gesture)
        }
    }

    /// Controls and window parts: a drag that begins on one never selects text.
    static let controlRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXScrollBar", "AXSlider",
        "AXSplitter", "AXToolbar", "AXWindow", "AXMenuBar", "AXMenuBarItem", "AXMenuItem", "AXDockItem", "AXTabGroup",
        "AXDisclosureTriangle", "AXIncrementor", "AXColorWell", "AXValueIndicator", "AXHandle",
    ]

    /// Drags that start on controls, window chrome or file lists are not text selections.
    static let nonTextRoles = controlRoles.union(["AXImage", "AXRow", "AXCell", "AXOutline", "AXList", "AXTable", "AXSecureTextField"])

    /// Roles that positively identify text.
    static let textRoles: Set<String> = ["AXStaticText", "AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXWebArea"]

    /// Containers a drag can start in without selecting text: lists, tables, outlines, toolbars
    /// and controls. A text label inside one is still not a text selection.
    static let listContainerRoles: Set<String> = [
        "AXRow", "AXCell", "AXTable", "AXOutline", "AXList", "AXBrowser", "AXToolbar", "AXTabGroup",
        "AXButton", "AXPopUpButton", "AXMenuButton", "AXMenu", "AXMenuBar", "AXMenuItem", "AXSegmentedControl",
        "AXScrollBar", "AXSlider", "AXRadioGroup", "AXGrid", "AXSourceList", "?",
    ]

    /// True when walking up from the element under the drag (nearest parent first) reaches
    /// text content before any list or control. Web content and text views end the walk with a yes.
    static func insideTextContent(ancestors: [String]) -> Bool {
        for role in ancestors {
            if role == "AXWebArea" || role == "AXTextArea" || role == "AXTextField" { return true }
            if listContainerRoles.contains(role) { return false }
        }
        return true
    }

    /// The Cmd+C fallback fails closed. It runs only when secure input is off, both the focused
    /// element and the element under the drag start can be read, neither is a password field,
    /// the drag did not start on a control, and at least one of them is positively text.
    static func fallbackAllowed(secureInput: Bool, focus: (role: String, subrole: String)?,
                                hit: (role: String, subrole: String)?, hitAncestors: [String] = []) -> Bool {
        guard !secureInput, let focus, let hit, insideTextContent(ancestors: hitAncestors) else { return false }
        func secure(_ r: (role: String, subrole: String)) -> Bool {
            r.role == "AXSecureTextField" || r.subrole == kAXSecureTextFieldSubrole
        }
        guard !secure(focus), !secure(hit), !nonTextRoles.contains(hit.role) else { return false }
        return textRoles.contains(focus.role) || textRoles.contains(hit.role)
    }

    // MARK: Handing over

    private func deliver(text: String, pid: pid_t, bundleID: String?, element: AXUIElement?, range: CFRange?, editable: Bool,
                         bounds: AXBounds?, gesture: Gesture) {
        let analysis = TextAnalysis(text)
        let continues = holdingBar
        holdingBar = false
        guard !analysis.isBlank else {
            if continues { onDismiss?() }
            return
        }
        last = (pid, text, Date())
        watchExit(of: pid)
        var window: CGRect?
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        if case .mouse = gesture, press.window != 0 { window = Placement.cocoaRect(fromAX: press.frame, primaryHeight: primaryHeight) }
        let anchor = Self.anchor(bounds: bounds, gesture: gesture, window: window, primaryHeight: primaryHeight, screens: NSScreen.screens.map(\.frame))
        log.debug("selection: \(analysis.characterCount, privacy: .public) chars in \(bundleID ?? "?", privacy: .public)")
        onSelection?(SelectionContext(text: text, analysis: analysis, pid: pid, bundleID: bundleID, element: element, range: range,
                                      editable: editable, anchor: anchor, continuesClick: continues))
    }

    /// What the bar points at: the selection where the app reports a sane one, cut to the part inside its
    /// window. A selection too tall for that is pointed at where the user is: the pointer after a mouse
    /// selection, the end that is on screen after a keyboard one. Without any of it, the pointer.
    static func anchor(bounds: AXBounds?, gesture: Gesture, window: CGRect?, primaryHeight: CGFloat, screens: [CGRect]) -> Placement.Anchor {
        func visible(_ ax: CGRect?) -> CGRect? {
            guard let ax else { return nil }
            var rect = Placement.cocoaRect(fromAX: ax, primaryHeight: primaryHeight)
            if let window { rect = rect.intersection(window) }
            guard !rect.isNull, screens.contains(where: { $0.intersects(rect) }) else { return nil }
            return rect
        }
        var pointer = NSEvent.mouseLocation
        var byMouse = false
        if case .mouse(_, let up, _) = gesture { pointer = up; byMouse = true }
        switch bounds {
        case .whole(let ax):
            if let rect = visible(ax) { return Placement.Anchor(rect: rect, focus: byMouse ? pointer.x : rect.midX) }
        case .ends(let first, let last) where !byMouse:
            if let rect = visible(last) ?? visible(first) { return Placement.Anchor(rect: rect, focus: rect.midX) }
        default: break
        }
        return Placement.Anchor(rect: CGRect(x: pointer.x - 1, y: pointer.y - 10, width: 2, height: 20), focus: pointer.x)
    }
}
