import AppKit
import Darwin
import SwiftUI
import Translation

/// A floating panel that never takes focus from the app the user is working in.
final class FloatingPanel: NSPanel {
    /// Only the translation download prompt needs a key window.
    var allowsKey = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        // Hide Others, or a hidden launch, must not take this off the screen.
        canHide = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

/// Hosting view that takes the first click, so a button works while another app is active.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shows the bar and its cards, runs the actions, and dismisses on any outside input.
@MainActor
final class BarController {
    private let log = AppFacts.log("bar")
    private let model = BarModel()
    private let settings: AppSettings
    private let panel = FloatingPanel()
    private var hosting: FirstClickHostingView<BarRootView>?
    private let keyTap = KeyTap()
    private var scrollMonitor: Any?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var menuTokens: [NSObjectProtocol] = []
    /// What is selected. Nil while the bar only says something.
    private var context: SelectionContext?
    private var stage: Stage?
    /// The side the open card is on, and its height.
    private var cardSide: Placement.Side?
    private var cardHeight: CGFloat = 0
    /// The list a card was opened from, for the way back.
    private var cameFromList = false
    /// Bumped on every show, so late async results never land on a newer selection.
    private var session = 0
    /// The buttons for a selection, given what it names when that is known.
    var planActions: (SelectionContext, SelectionTopic?, SelectionReading?) -> [ActionKind] = { _, _, _ in [] }
    private var topicWork: Task<Void, Never>?
    private var writingWork: Task<Void, Never>?
    private var choicesWork: Task<Void, Never>?
    /// What the ready answers in the model are for.
    private var choicesTask: WritingTask?
    private var hideWork: DispatchWorkItem?
    private var fading: Task<Void, Never>?
    private var settleWork: DispatchWorkItem?
    /// What reading ahead found for the bar on screen.
    private var topic: SelectionTopic?
    private var reading: SelectionReading?
    private var effects = Effects.State()
    /// The keyboard belongs to someone else for a moment: an open menu, or macOS's download prompt.
    private var menuIsOpen = false
    private var isDownloading = false
    /// How far the page has scrolled under the bar.
    private var scrolled: CGFloat = 0
    private(set) var isVisible = false

    /// The app whose selection the bar is showing for.
    var shownFor: pid_t? { isVisible ? context?.pid ?? 0 : nil }

    init(settings: AppSettings) {
        self.settings = settings
        keyTap.handler = { [weak self] decision, session in self?.apply(decision, session) }
        keyTap.onRecovered = { [weak self] in
            self?.log.info("key tap had been switched off by the system and is on again")
            self?.setKeysLive(true)
        }
        keyTap.onFailed = { [weak self] in
            self?.log.error("key tap was switched off by the system and could not be turned on again")
            self?.setKeysLive(false)
        }
    }

    private var screens: [Placement.Screen] {
        NSScreen.screens.map { Placement.Screen(frame: $0.frame, visibleFrame: $0.visibleFrame, safeTop: $0.safeAreaInsets.top) }
    }

    // MARK: Show and hide

    func show(_ context: SelectionContext, actions: [ActionKind]) {
        guard !actions.isEmpty else {
            log.info("no action fits this selection")
            hide()
            return
        }
        // The next click of a multi-click replaces the bar in place: the same bar changes its
        // actions and moves, instead of one bar vanishing and another popping up.
        if context.continuesClick, isVisible, model.card == nil, model.feedback == nil {
            replaceInPlace(context, actions: actions)
            return
        }
        log.info("bar shown with \(actions.count, privacy: .public) actions")
        present(at: context.anchor, width: BarMetrics.rowWidth(actions.count)) {
            self.take(context, actions: actions)
        }
        Effects.haptic(.alignment, enabled: settings.haptics)
        Effects.announce(spoken(actions))
        readAhead(context)
    }

    /// Says something short where a selection is or was, with no buttons: why the bar did not come up, or
    /// how something ended after its bar had gone.
    func say(_ text: String, error: Bool = false, at anchor: Placement.Anchor? = nil) {
        guard !isVisible else { return flash(text, error: error) }
        let pointer = NSEvent.mouseLocation
        let place = anchor ?? Placement.Anchor(rect: CGRect(x: pointer.x - 1, y: pointer.y - 10, width: 2, height: 20), focus: pointer.x)
        present(at: place, width: 120) {
            self.context = nil
            self.model.feedback = text
            self.model.feedbackIsError = error
        }
        Effects.announce(text)
        hideSoon(after: error ? 2.2 : 1.2)
    }

    /// Everything a bar needs to come up, whatever is on it.
    private func present(at anchor: Placement.Anchor, width: CGFloat, fill: () -> Void) {
        stopWork()
        fading?.cancel()
        session += 1
        effects = Effects.current()
        stage = Stage(anchor: anchor, rowWidth: width, screens: screens)
        cardSide = nil
        installHosting()
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            model.reset()
            model.readDisplayOptions()
            fill()
            arrange()
        }
        if let stage { panel.setFrame(stage.panel, display: true) }
        panel.orderFrontRegardless()
        isVisible = true
        scrolled = 0
        startDismissWatchers()
        let shown = session
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible, self.session == shown else { return }
            withAnimation(self.effects.entrance) { self.model.appeared = true }
        }
    }

    private func take(_ context: SelectionContext, actions: [ActionKind]) {
        self.context = context
        topic = TopicReader.known(context.analysis)
        reading = nil
        model.actions = actions
        model.editable = context.editable
        model.selectedText = context.text
        model.writingTasks = WritingTask.relevant(for: context.analysis, editable: context.editable)
        model.note = Self.answer(to: context.analysis, actions)
        model.forgetChoices()
        choicesTask = nil
    }

    /// A sum or an amount has its answer at once, beside the bar.
    private static func answer(to a: TextAnalysis, _ actions: [ActionKind]) -> BarModel.Note? {
        if actions.contains(.convert), let conversion = a.conversion {
            return .answer(conversion.place.map { "\(conversion.result) in \($0)" } ?? conversion.result, copy: conversion.result)
        }
        if actions.contains(.calculate), let value = a.mathResult {
            let result = MathEvaluator.format(value)
            return .answer("= \(result)", copy: result)
        }
        return nil
    }

    private func replaceInPlace(_ context: SelectionContext, actions: [ActionKind]) {
        log.info("bar updated to \(actions.count, privacy: .public) actions")
        stopWork()
        session += 1
        let next = Stage(anchor: context.anchor, rowWidth: BarMetrics.rowWidth(actions.count), screens: screens, keeping: stage)
        if next.panel != stage?.panel { panel.setFrame(next.panel, display: true) }
        stage = next
        change {
            model.hovered = nil
            take(context, actions: actions)
        }
        Effects.announce(spoken(actions))
        readAhead(context)
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        stopWork()
        stopDismissWatchers()
        giveFocusBack()
        context = nil
        settleMemory()
        withAnimation(Effects.exit) { model.appeared = false }
        fading = Task { [weak self] in
            try? await Task.sleep(for: Effects.exitTime)
            guard let self, !Task.isCancelled, !self.isVisible else { return }
            self.panel.orderOut(nil)
            self.model.reset()
            self.stage = nil
        }
    }

    /// Inkbar is quitting.
    func close() {
        hide()
        fading?.cancel()
        panel.orderOut(nil)
    }

    private func hideSoon(after seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func stopWork() {
        hideWork?.cancel()
        topicWork?.cancel()
        writingWork?.cancel()
        choicesWork?.cancel()
        topicWork = nil
        writingWork = nil
        choicesWork = nil
    }

    /// Once selecting has stopped for a while, hands freed heap back to the system.
    private func settleMemory() {
        settleWork?.cancel()
        let work = DispatchWorkItem { malloc_zone_pressure_relief(nil, 0) }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    private func installHosting() {
        guard hosting == nil else { return }
        let view = FirstClickHostingView(rootView: BarRootView(model: model, handlers: handlers()))
        // The panel's size is the stage's, never the view's.
        view.sizingOptions = []
        panel.contentView = view
        hosting = view
    }

    // MARK: Layout

    /// Changes what the bar shows and where, on one clock.
    private func change(_ body: () -> Void) {
        withAnimation(effects.change) {
            body()
            arrange()
        }
        syncKeyGate()
        keyTap.ensureEnabled()
    }

    /// Pins the bar, its card, its note and its hint in the panel. The edge that faces the selection stays
    /// put, so a card grows out of the bar and the row of buttons never moves for anything beside it.
    private func arrange() {
        guard let stage else { return }
        var layout = BarLayout()
        let gap = BarMetrics.gap
        let row = stage.row
        layout.width = stage.panel.width
        if model.card != nil {
            let side = cardSide ?? stage.side
            // A card taller than the room on its side gives way towards the selection.
            let over = max(0, cardHeight - stage.room(side))
            let edge = stage.y(stage.edge(side)) + (side == .above ? over : -over)
            layout.surface = .init(side: side, x: stage.x(Placement.centre(row.midX, width: BarMetrics.cardWidth, in: stage.area)), y: edge)
        } else {
            layout.surface = .init(side: stage.side, x: stage.x(row.midX), y: stage.y(stage.edge(stage.side)))
        }
        // The note goes on the far side of the row, or across the selection when there is no room for it.
        let outer: Placement.Side = stage.side, inner: Placement.Side = outer == .above ? .below : .above
        let noteHeight = model.note?.room ?? 0
        let beyond = outer == .above ? row.maxY + gap : row.minY - gap
        let room = outer == .above ? stage.area.maxY - beyond : beyond - stage.area.minY
        if room >= noteHeight || stage.room(inner) < noteHeight {
            layout.note = .init(side: outer, x: stage.x(row.midX), y: stage.y(beyond))
        } else {
            layout.note = .init(side: inner, x: stage.x(row.midX), y: stage.y(stage.edge(inner)))
        }
        // The hint too, unless the note is there or the screen ends: then it lies between the row and the text.
        let hintHeight: CGFloat = 28
        let noteIsBeyond = model.note != nil && layout.note.side == outer
        let hintSide = noteIsBeyond || room < hintHeight ? inner : outer
        let hintEdge = hintSide == .above ? row.maxY + gap : row.minY - gap
        layout.hint = .init(side: hintSide, x: 0, y: stage.y(hintEdge))
        if model.layout != layout { model.layout = layout }
    }

    private func sized(_ height: CGFloat) {
        guard model.card != nil, abs(height - cardHeight) > 0.5 else { return }
        cardHeight = height
        guard let stage, height > stage.room(cardSide ?? stage.side) || model.layout.surface.y != stage.y(stage.edge(cardSide ?? stage.side)) else { return }
        withAnimation(effects.change) { arrange() }
    }

    // MARK: Read ahead

    /// Reads the selection on this Mac while the user looks at it, and gets the next step ready. The
    /// bar never waits: buttons slide in at the end of the row, so nothing moves under the pointer,
    /// and the note beside the bar writes itself.
    private func readAhead(_ context: SelectionContext) {
        let a = context.analysis
        guard Intelligence.isAvailable else { return }
        let token = session
        let current = { [weak self] in
            guard let self, !Task.isCancelled else { return false }
            return self.isVisible && self.session == token && self.model.card == nil && self.model.feedback == nil
        }
        topicWork = Task { [weak self] in
            if self?.topic == nil, TopicReader.canRead(a),
               !ActionKind.topicActions.isDisjoint(with: self?.settings.enabledActions ?? []) {
                guard let found = await TopicReader.read(a), current(), let self else { return }
                self.topic = found
                self.refreshActions(context)
            }
            guard let self, self.settings.readAhead, self.topic == nil || self.topic == .other,
                  SelectionReader.canRead(a) else { return }
            let kind = await SelectionReader.kind(of: a)
            guard current() else { return }
            self.log.debug("read ahead: \(kind.rawValue, privacy: .public)")
            switch kind {
            case .event:
                guard let draft = await SelectionReader.event(from: a), current() else { return }
                self.found(.event(draft), context)
            case .contact:
                guard let draft = await SelectionReader.contact(from: a), current() else { return }
                self.found(.contact(draft), context)
            case .tasks:
                let tasks = await SelectionReader.tasks(from: a)
                guard !tasks.isEmpty, current() else { return }
                self.found(.tasks(tasks), context)
            case .message:
                guard !context.editable else { return }
                self.found(.message, context)
                self.prepareChoices(.reply, on: context.text)
            case .passage, .problem, .term:
                await SelectionReader.glance(for: kind, of: a) { text in
                    guard current(), !text.isEmpty else { return }
                    self.change { self.model.note = .written(text) }
                }
                if current(), let note = self.model.note { Effects.announce(note.text) }
            case .other:
                break
            }
        }
    }

    private func found(_ reading: SelectionReading, _ context: SelectionContext) {
        self.reading = reading
        refreshActions(context)
    }

    /// Puts the buttons that reading ahead earned at the end of the row.
    private func refreshActions(_ context: SelectionContext) {
        let actions = ActionPlanner.extended(model.actions, with: planActions(context, topic, reading))
        guard actions != model.actions else { return }
        change {
            model.actions = actions
            stage?.growRow(to: BarMetrics.rowWidth(actions.count))
        }
        Effects.announce(spoken(actions))
    }

    // MARK: Dismissal

    private func startDismissWatchers() {
        removeMonitors()
        setKeysLive(keyTap.enable(currentKeyGate(live: true)))
        // The tap is the only thing that can swallow a key. It runs on its own thread and decides
        // from a snapshot, so a busy main thread cannot make the system switch it off; should that
        // happen anyway (the system also does it for other reasons), keys sent meanwhile pass it by.
        // This monitor still sees them, so Esc and typing close the bar even then. A key the tap
        // swallowed never reaches it.
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.cgEvent.map(KeySynth.isOwn) != true else { return }
            MainActor.assumeIsolated {
                guard let self, !self.menuIsOpen, !self.isDownloading else { return }
                self.hide()
            }
        }
        scrollMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let moved = max(abs(event.scrollingDeltaX), abs(event.scrollingDeltaY))
            guard Effects.scrolls(phase: event.phase, momentumPhase: event.momentumPhase, delta: moved) else { return }
            // One notch of a wheel is a real scroll. On a trackpad a finger that only settles is not.
            let distance = event.hasPreciseScrollingDeltas ? moved : 10
            MainActor.assumeIsolated {
                guard let self else { return }
                self.scrolled += distance
                if self.scrolled > 3 { self.hide() }
            }
        }
        // A click in one of Inkbar's own windows. Clicks anywhere else reach the selection monitor.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window !== self.panel, !self.menuIsOpen, !self.isDownloading { self.hide() }
            return event
        }
        for (name, open) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            menuTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.menuIsOpen = open
                    self?.syncKeyGate()
                }
            })
        }
    }

    private func stopDismissWatchers() {
        syncKeyGate()
        keyTap.disable()
        removeMonitors()
        menuIsOpen = false
        isDownloading = false
    }

    private func removeMonitors() {
        for monitor in [scrollMonitor, keyMonitor, clickMonitor] { if let monitor { NSEvent.removeMonitor(monitor) } }
        scrollMonitor = nil
        keyMonitor = nil
        clickMonitor = nil
        menuTokens.forEach(NotificationCenter.default.removeObserver)
        menuTokens = []
    }

    // MARK: Keys

    /// The live state, as the key tap's thread needs it.
    private func currentKeyGate(live: Bool? = nil) -> KeyGate {
        let live = live ?? model.keysLive
        return KeyGate(session: session, visible: isVisible, suspended: menuIsOpen || isDownloading, cardOpen: model.card != nil,
                       feedbackOpen: model.feedback != nil, numberKeys: live && settings.numberKeys && context != nil,
                       actionCount: model.actions.count, rowCount: model.rowCount, cardHasText: model.cardText != nil,
                       copyKey: Int64(KeySynth.copyKey), shortcut: settings.shortcut)
    }

    private func syncKeyGate() { keyTap.update(currentKeyGate()) }

    /// The keys and their hints follow the tap, so the bar never shows a key that would be typed into the
    /// document instead.
    private func setKeysLive(_ live: Bool) {
        model.keysLive = live
        model.numberKeys = live && settings.numberKeys
        syncKeyGate()
    }

    /// Carries out what the key tap decided, on the main thread. The key itself is already swallowed
    /// or passed; the state may have moved on since, so each case checks it again.
    private func apply(_ decision: KeyDecision, _ session: Int) {
        guard isVisible, session == self.session else { return }
        switch decision {
        case .pass, .ignore: break
        case .close, .dismissAndPass: hide()
        case .action(let index):
            guard model.card == nil, model.feedback == nil, model.actions.indices.contains(index) else { return }
            // The button that ran shows it, whichever key it was.
            model.hovered = model.actions[index]
            perform(model.actions[index])
        case .row(let index): pick(index)
        case .move(let step):
            guard model.rowCount > 0 else { return }
            let from = model.highlighted ?? (step > 0 ? -1 : model.rowCount)
            model.highlighted = min(max(from + step, 0), model.rowCount - 1)
        case .confirm: confirm()
        case .copyCard:
            if let text = model.cardText { copy(text) }
        case .back: back()
        }
    }

    /// What VoiceOver says when the bar appears. Numbers only when the keys really work.
    private func spoken(_ actions: [ActionKind]) -> String {
        let names = actions.prefix(9).enumerated().map { model.numberKeys ? "\($0.offset + 1) \($0.element.title)" : $0.element.title }
        let note = model.note.map { "\($0.text). " } ?? ""
        return "\(note)Inkbar: \(names.joined(separator: ", ")). Escape closes."
    }

    // MARK: Handlers

    private func handlers() -> BarHandlers {
        var h = BarHandlers()
        h.perform = { [weak self] kind in self?.click { $0.perform(kind) } }
        h.copy = { [weak self] text in self?.click { $0.copy(text) } }
        h.confirm = { [weak self] in self?.click { $0.confirm() } }
        h.pick = { [weak self] index in self?.click { $0.pick(index) } }
        h.back = { [weak self] in self?.click { $0.back() } }
        h.close = { [weak self] in self?.click { $0.hide() } }
        h.translateInto = { [weak self] code in
            guard let self, self.isVisible, let context = self.context else { return }
            self.translate(context.text, into: code)
        }
        h.translated = { [weak self] outcome in self?.downloaded(outcome) }
        h.openTranslationSettings = { [weak self] in
            self?.click { me in
                // Language & Region, where Translation Languages lives.
                Self.openSettings("com.apple.Localization-Settings.extension")
                me.hide()
            }
        }
        h.sized = { [weak self] height in self?.sized(height) }
        return h
    }

    /// Runs a click on the bar or its card. The second half of a double-click is not one: it would land on
    /// whatever just appeared under the pointer.
    private func click(_ body: (BarController) -> Void) {
        guard isVisible else { return }
        if let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown, event.clickCount > 1 { return }
        body(self)
    }

    private static func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:\(pane)") { NSWorkspace.shared.open(url) }
    }

    // MARK: Actions

    private func perform(_ kind: ActionKind) {
        guard isVisible, model.card == nil, model.feedback == nil, let context else { return }
        let a = context.analysis
        log.debug("action \(kind.rawValue, privacy: .public)")
        Effects.haptic(.generic, enabled: settings.haptics)
        switch kind {
        case .copy: copy(context.text)
        case .cleanCopy:
            Clipboard.copy(TextCleaner.clean(context.text))
            flash("Copied clean")
        case .pasteClean:
            guard let clip = Clipboard.plainText() else { return flash("The clipboard has no text", error: true) }
            insert(TextCleaner.clean(clip))
        case .search: open(Links.search(a.trimmed, engine: settings.engine))
        case .letterboxd: open(Links.letterboxd(a.trimmed))
        case .imdb: open(Links.imdb(a.trimmed))
        case .openURL: open(a.url.map { Links.upgraded(URL(string: TextCleaner.cleanURL($0.absoluteString)) ?? $0) })
        case .email: open(a.email.flatMap(Links.mail))
        case .call: open(a.phone.flatMap(Links.call))
        case .maps: open(Links.maps(a.address ?? a.trimmed))
        case .shop: open(Links.shop(a.trimmed))
        case .amazon: open(Links.amazon(a.trimmed))
        case .wikipedia: open(Links.wikipedia(a.trimmed))
        case .goodreads: open(Links.goodreads(a.trimmed))
        case .appleMusic: open(Links.appleMusic(a.trimmed))
        case .define: open(Links.define(a.trimmed))
        case .calculate:
            guard let value = a.mathResult else { return }
            openCard(.calculation(expression: a.trimmed, result: MathEvaluator.format(value)))
        case .convert:
            guard let conversion = a.conversion else { return }
            openCard(.conversion(conversion))
        case .count: openCard(.count(words: a.wordCount, characters: a.characterCount, lines: max(1, a.lineCount)))
        case .changeCase: openCard(.changeCase)
        case .addEvent: if case .event(let draft)? = reading { openCard(.event(draft)) }
        case .addContact: if case .contact(let draft)? = reading { openCard(.contact(draft)) }
        case .addTasks: if case .tasks(let list)? = reading { openCard(.tasks(list)) }
        case .replies: showChoices(.reply)
        case .intelligence:
            if model.writingTasks.count == 1, let only = model.writingTasks.first {
                write(only)
            } else {
                openCard(.writing(task: nil, text: "", done: false, error: nil))
            }
        case .translate: translate(context.text, into: context.analysis.language.flatMap(settings.target) ?? settings.effectiveTarget)
        }
    }

    private func copy(_ text: String) {
        Clipboard.copy(text)
        flash("Copied")
    }

    private func open(_ url: URL?) {
        if Links.open(url) {
            hide()
        } else {
            flash(url == nil ? "No link could be made from this" : "No app can open this link", error: true)
        }
    }

    /// Puts text in the selection's place. What cannot go there is never lost: it goes on the clipboard.
    private func insert(_ text: String) {
        guard let context, context.editable else { return }
        let new = TextInserter.keepingEdges(of: context.text, text)
        hide()
        Task { [weak self] in
            guard await !TextInserter.replace(context, with: new) else { return }
            Clipboard.copy(new)
            self?.say("That text cannot be changed here. Copied instead", error: true, at: context.anchor)
        }
    }

    private func flash(_ text: String, error: Bool = false) {
        change {
            model.card = nil
            model.note = nil
            model.feedback = text
            model.feedbackIsError = error
        }
        Effects.announce(text)
        hideSoon(after: error ? 2 : 0.8)
    }

    // MARK: Cards

    private func openCard(_ card: BarModel.Card) {
        if model.card == nil, let stage {
            cardHeight = 0
            cardSide = stage.cardSide(height: card.likelyHeight(for: model.selectedText))
            cameFromList = false
        }
        change {
            model.hovered = nil
            model.highlighted = nil
            model.card = card
        }
    }

    /// One step back: from an answer to the list it was picked from, from a card to the bar.
    private func back() {
        guard model.card != nil, context != nil else { return }
        writingWork?.cancel()
        writingWork = nil
        endDownload()
        let toList = cameFromList
        cameFromList = false
        change {
            model.highlighted = nil
            model.writingNeedsSettings = false
            model.card = toList ? .writing(task: nil, text: "", done: false, error: nil) : nil
            if !toList { cardSide = nil }
        }
    }

    /// The open card's main button, or its highlighted row.
    private func confirm() {
        guard isVisible, let card = model.card else { return }
        if let replacement = model.cardReplacement { return insert(replacement) }
        switch card {
        case .translation(.needsDownload?): startDownload()
        case .writing(nil, _, _, _), .changeCase, .choices:
            if model.writingNeedsSettings { return openIntelligenceSettings() }
            if let row = model.highlighted { pick(row) }
        case .writing where model.writingNeedsSettings: openIntelligenceSettings()
        case .event(let draft): hand("Calendar") { await Handoff.addEvent(draft) }
        case .contact(let draft): hand("Contacts") { await Handoff.addContact(draft) }
        case .tasks(let list): addReminders(list)
        case .remindersOff:
            Handoff.openRemindersSettings()
            hide()
        default: if let text = model.cardText { copy(text) }
        }
    }

    private func pick(_ index: Int) {
        guard isVisible, let context, index >= 0, index < model.rowCount else { return }
        model.highlighted = index
        switch model.card {
        case .changeCase?:
            let result = TextAnalysis.transform(context.text, to: TextAnalysis.Case.allCases[index])
            context.editable ? insert(result) : copy(result)
        case .writing(nil, _, _, _)?: write(model.writingTasks[index])
        case .choices?:
            // A ready answer stands in for the selection where it can, and goes on the clipboard otherwise.
            let answer = model.choices[index].text
            context.editable ? insert(answer) : copy(answer)
        default: break
        }
    }

    private func openIntelligenceSettings() {
        Self.openSettings("com.apple.Siri-Settings.extension")
        hide()
    }

    /// Hands a draft to the app that owns it, which asks before it adds anything.
    private func hand(_ app: String, _ work: @escaping @MainActor () async -> Bool) {
        let token = session, anchor = stage?.anchor
        Task { [weak self] in
            let taken = await work()
            guard let self, taken == false || (self.isVisible && self.session == token) else { return }
            self.say(taken ? "Sent to \(app)" : "\(app) did not take it", error: !taken, at: anchor)
        }
    }

    private func addReminders(_ list: [String]) {
        guard Handoff.remindersAllowed else { return openCard(.remindersOff) }
        let token = session, anchor = stage?.anchor
        Task { [weak self] in
            let result = await Handoff.addReminders(list)
            // macOS may have asked in between, and answering it closed the card.
            guard let self, self.session == token else { return }
            switch result {
            case .added: self.say("Added to Reminders", at: anchor)
            case .refused: self.say("Reminders is off for Inkbar in System Settings", error: true, at: anchor)
            case .failed: self.say("Reminders did not take it", error: true, at: anchor)
            }
        }
    }

    // MARK: Apple Intelligence

    /// Streams the on-device model's answer into the card, which grows with it.
    private func write(_ task: WritingTask) {
        guard isVisible, let context else { return }
        let fromList = model.card != nil
        if task == .reply || task == .rewrite {
            showChoices(task)
            cameFromList = fromList
            return
        }
        guard Intelligence.isAvailable else { return showUnavailable(task, fromList: fromList) }
        openCard(.writing(task: task, text: "", done: false, error: nil))
        cameFromList = fromList
        let token = session
        writingWork?.cancel()
        writingWork = Task { [weak self] in
            @MainActor func show(_ text: String, done: Bool, error: String? = nil) {
                guard let self, self.isVisible, self.session == token, !Task.isCancelled else { return }
                self.change { self.model.card = .writing(task: task, text: text, done: done, error: error) }
            }
            do {
                let result = try await Intelligence.run(task, on: context.text) { show($0, done: false) }
                show(result, done: true, error: result.isEmpty ? "Apple Intelligence returned nothing. Try again." : nil)
                if !Task.isCancelled { Effects.announce("\(task.title) ready. \(result)") }
            } catch is CancellationError {
            } catch {
                show("", done: true, error: Intelligence.message(for: error))
            }
        }
    }

    private func showUnavailable(_ task: WritingTask, fromList: Bool) {
        openCard(.writing(task: task, text: "", done: true, error: Intelligence.statusMessage))
        model.writingNeedsSettings = Intelligence.status == .notEnabled
        cameFromList = fromList
    }

    /// Opens the three-answer card. Replies read ahead may be there already.
    private func showChoices(_ task: WritingTask) {
        guard let context else { return }
        guard Intelligence.isAvailable else { return showUnavailable(task, fromList: model.card != nil) }
        // What is there can be from the other task, or have failed. Asking for a rewrite again means new ones.
        if task == .rewrite || choicesTask != task || model.choicesError != nil { prepareChoices(task, on: context.text) }
        openCard(.choices(task))
    }

    private func prepareChoices(_ task: WritingTask, on text: String) {
        let token = session
        choicesWork?.cancel()
        model.forgetChoices()
        choicesTask = task
        choicesWork = Task { [weak self] in
            @MainActor func current() -> BarController? {
                guard let self, self.isVisible, self.session == token, !Task.isCancelled else { return nil }
                return self
            }
            do {
                try await SelectionReader.stream(task, on: text) { list in
                    if let me = current() { me.change { me.model.choices = list } }
                }
                guard let me = current() else { return }
                me.change {
                    me.model.choicesDone = true
                    if me.model.choices.isEmpty { me.model.choicesError = "Apple Intelligence returned nothing. Try again." }
                }
                if me.model.card != nil { Effects.announce("\(task.title) ready.") }
            } catch is CancellationError {
            } catch {
                guard let me = current() else { return }
                me.change {
                    me.model.choicesDone = true
                    me.model.choicesError = Intelligence.message(for: error)
                }
            }
        }
    }

    // MARK: Translation

    private func translate(_ text: String, into target: String) {
        endDownload()
        openCard(.translation(nil))
        let token = session
        writingWork?.cancel()
        writingWork = Task { [weak self] in
            async let languages = Translator.supportedTargets()
            let outcome = await Translator.translate(text, to: target)
            let known = await languages
            guard let self, self.isVisible, self.session == token, !Task.isCancelled, self.model.card == .translation(nil) else { return }
            self.model.languages = known
            self.finishTranslation(outcome)
        }
    }

    private func finishTranslation(_ outcome: Translator.Outcome) {
        if case .needsDownload(let source, let target) = outcome {
            model.translationSource = source
            model.translationTarget = target
        }
        change { model.card = .translation(outcome) }
        if case .translated(let text, _, _) = outcome { Effects.announce(text) }
    }

    /// The user asked to download: SwiftUI's translationTask shows the system prompt, which needs Inkbar
    /// active and the card with the keyboard, for this step only.
    private func startDownload() {
        guard isVisible, !model.translationSource.isEmpty else { return }
        isDownloading = true
        syncKeyGate()
        panel.allowsKey = true
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        change { model.card = .translation(nil) }
        model.translationConfig = TranslationSession.Configuration(
            source: Locale.Language(identifier: model.translationSource),
            target: Locale.Language(identifier: model.translationTarget))
    }

    private func downloaded(_ outcome: Translator.Outcome) {
        guard isVisible, isDownloading else { return }
        endDownload()
        finishTranslation(outcome)
    }

    private func endDownload() {
        guard isDownloading else { return }
        isDownloading = false
        model.translationConfig = nil
        syncKeyGate()
        giveFocusBack()
    }

    /// The app the text is in gets the keyboard back after the download prompt had it.
    private func giveFocusBack() {
        guard panel.allowsKey else { return }
        panel.allowsKey = false
        if NSApp.isActive, !AppWindows.shared.anyOpen, let pid = context?.pid { AXText.bringForward(pid: pid) }
    }
}
