import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let log = AppFacts.log("app")
    private let settings = AppSettings.shared
    private var statusItem: NSStatusItem?
    private lazy var bar = BarController(settings: settings)
    private lazy var monitor = SelectionMonitor(settings: settings)
    /// The bar was asked for and is on its way.
    private var isAsking = false
    /// The running app, for App Intents that act on it.
    static weak var shared: AppDelegate?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Relocate.offerIfNeeded() { return }
        Self.shared = self
        Shell.start(self, access: [
            .accessibility("To see what you select and where it is, and to type a replacement when you ask for one."),
        ])
        bar.planActions = { [settings] context, topic, reading in
            Self.plan(context, topic, reading, settings)
        }
        monitor.shownFor = { [weak self] in self?.bar.shownFor }
        monitor.onDismiss = { [weak self] in self?.bar.hide() }
        monitor.onSelection = { [weak self] context in
            guard let bar = self?.bar else { return }
            bar.show(context, actions: bar.planActions(context, TopicReader.known(context.analysis), nil))
        }
        settings.onPausedChange = { [weak self] in self?.applyState() }
        settings.onMenuBarIconChange = { [weak self] in self?.applyStatusItem() }
        settings.onShortcutChange = { [settings] in HotKey.shared.set(settings.shortcut) }
        HotKey.shared.onPress = { [weak self] in self?.toggleBar() }
        HotKey.shared.set(settings.shortcut)
        AccessCenter.shared.onChange = { [weak self] in self?.applyState() }
        applyStatusItem()
        applyState()
        Shell.showAtLaunch()
        log.info("launched, ready: \(AccessCenter.shared.ready, privacy: .public), menu bar icon: \(self.settings.showMenuBarIcon, privacy: .public)")
    }

    private var trusted: Bool { AccessCenter.shared["accessibility"]?.isAllowed ?? false }

    private static func plan(_ context: SelectionContext, _ topic: SelectionTopic?, _ reading: SelectionReading?, _ settings: AppSettings) -> [ActionKind] {
        let a = context.analysis, enabled = settings.enabledActions
        return ActionPlanner.actions(
            order: settings.order, enabled: enabled, analysis: a, editable: context.editable,
            // The clipboard is looked at only when Paste Clean could show.
            clipboardHasText: context.editable && enabled.contains(.pasteClean) && Clipboard.hasPlainText(),
            translates: a.language.map { Translator.knows($0) && settings.target(for: $0) != nil } ?? false,
            intelligence: Intelligence.isAvailable && Intelligence.supports(language: a.language),
            topic: topic, reading: reading)
    }

    /// Shows the menu bar icon only when the setting is on. Everything it offers is also in Settings.
    private func applyStatusItem() {
        if settings.showMenuBarIcon {
            guard statusItem == nil else { return updateIcon() }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.autosaveName = "Inkbar"
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
            updateIcon()
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    /// Runs the monitor only when it can work and is wanted.
    private func applyState() {
        if trusted, !settings.isPaused {
            monitor.start()
            Task { _ = await Translator.supportedTargets() }
        } else {
            monitor.stop()
            bar.hide()
        }
        updateIcon()
    }

    private var stateLine: String {
        if !trusted { return "Needs your permission" }
        if settings.paused { return "Paused" }
        if settings.focusPaused { return "Paused by Focus" }
        return "On"
    }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        button.image = BrandMark.menuBarImage(description: "Inkbar")
        let off = settings.isPaused || !trusted
        button.appearsDisabled = off
        button.toolTip = off ? "Inkbar: \(stateLine)" : "Inkbar"
    }

    // MARK: The bar on demand

    /// The shortcut brings the bar up, and takes it down again.
    private func toggleBar() {
        if bar.isVisible { bar.hide() } else { showBar() }
    }

    /// From the shortcut or the menu. What stands in the way is said where the user is looking.
    private func showBar() {
        guard !isAsking else { return }
        isAsking = true
        Task {
            defer { isAsking = false }
            let outcome = await monitor.presentCurrentSelection()
            if outcome == .needsAccess {
                SettingsWindow.shared.show(page: SettingsPage.permissionsID)
            } else if let problem = Self.problem(outcome) {
                bar.say(problem, error: true)
            }
        }
    }

    private static func problem(_ outcome: SelectionMonitor.Outcome) -> String? {
        switch outcome {
        case .shown: nil
        case .needsAccess: "Inkbar needs your permission first"
        case .paused: "Inkbar is paused"
        case .offInThisApp: "Inkbar is off in this app"
        case .secure: "Inkbar stays out of password fields"
        case .nothingSelected: "No text is selected"
        }
    }

    /// For the Show Inkbar intent. Nil when the bar came up, else why it did not.
    func showForCurrentSelection() async -> String? {
        let outcome = await monitor.presentCurrentSelection()
        if outcome == .needsAccess { SettingsWindow.shared.show(page: SettingsPage.permissionsID) }
        return Self.problem(outcome).map { "\($0)." }
    }

    // MARK: Reopen, quit

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Shell.reopen()
        return false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // Inkbar changes nothing outside itself. What it borrowed or handed over goes back or away.
        ClipboardLoan.settle()
        Handoff.clear()
        guard Self.shared != nil else { return }
        monitor.stop()
        bar.close()
    }

    // MARK: Menu

    private func pauseItem(symbol: String? = nil) -> NSMenuItem {
        ActionItem("Pause Inkbar", symbol: symbol, on: settings.paused) { [settings] in settings.paused.toggle() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        AccessCenter.shared.refresh()
        menu.removeAllItems()
        menu.addItem(.header(state: stateLine))
        if let needed = NSMenuItem.accessNeeded() { menu.addItem(needed) }
        menu.addItem(.separator())
        if trusted, !settings.isPaused {
            // Once the menu has closed, so the app with the selection has the front to itself again.
            menu.addItem(ActionItem("Show Bar for Selection", symbol: "text.cursor") { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.showBar() }
            })
        }
        menu.addItem(pauseItem(symbol: "pause.circle"))
        NSMenuItem.standardEnd().forEach(menu.addItem)
    }

    /// The Dock icon shows while a window is open, and offers the same switch.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(pauseItem())
        return menu
    }
}

extension AppDelegate: ShellHost {
    var tagline: String { "Actions for any text you select, on this Mac." }
    var welcomeLine: String { "Select text in any app and get a bar of actions for it." }
    var welcomeScene: AnyView { AnyView(BarScene()) }
    var onboardingDone: Bool {
        get { settings.onboardingDone }
        set { settings.onboardingDone = newValue }
    }
    var pause: PauseSwitch? { PauseSwitch(isOn: { [settings] in settings.paused }, toggle: { [settings] in settings.paused.toggle() }) }

    var tips: [Tip] {
        [Tip(what: "Show the bar", how: "Drag, double-click, or Shift and the arrow keys"),
         Tip(what: "Run an action", how: "Click it, or press 1 to 9"),
         Tip(what: "Use a card’s answer", how: "Return presses its main button, Command-C copies"),
         Tip(what: "Pick from a list", how: "1 to 9, or the arrow keys and Return"),
         Tip(what: "Go back", how: "The left arrow"),
         Tip(what: "Close it", how: "Esc, or type, scroll or click elsewhere")]
    }

    var pages: [SettingsPage] {
        [SettingsPage("bar", "Bar", symbol: "ellipsis.rectangle") { BarPane() },
         SettingsPage("actions", "Actions", symbol: "square.grid.2x2") { ActionsPane() },
         SettingsPage("language", "Language & Search", symbol: "character.bubble") { LanguagePane() },
         SettingsPage("apps", "Apps", symbol: "macwindow") { AppsPane() },
         SettingsPage("general", "General", symbol: "gearshape", section: "") { GeneralPane() },
         .permissions(note: "Inkbar makes no network requests and never logs or stores what you select. The first time you add tasks to Reminders, macOS asks for that too."),
         .about]
    }
}
