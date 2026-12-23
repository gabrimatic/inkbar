import SwiftUI
import UniformTypeIdentifiers

// MARK: - Bar

struct BarPane: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        SettingsForm {
            Section {
                BarScene()
                    .frame(height: 176)
                    .frame(maxWidth: .infinity)
                    .opacity(settings.isPaused ? 0.4 : 1)
                    .listRowInsets(EdgeInsets())
                    .accessibilityHidden(true)
                Picker(selection: $settings.trigger) {
                    ForEach(TriggerMode.allCases) { Text($0.title).tag($0) }
                } label: {
                    RowLabel("Show the bar")
                }
                .pickerStyle(.segmented)
                Picker(selection: $settings.triggerKey) {
                    ForEach(TriggerKey.allCases) { Text($0.title).tag($0) }
                } label: {
                    RowLabel("Key to hold", settings.trigger == .automatic
                             ? "For apps set to “Only with the key held” in Apps."
                             : "Hold it as you finish a selection.")
                }
                .tint(Look.text)
            }
            Section {
                LabeledContent {
                    ShortcutRecorder()
                } label: {
                    RowLabel("Shortcut", "Shows the bar for any selection, also after Command-A or Find.")
                }
            }
            Section {
                Toggle(isOn: $settings.numberKeys) {
                    RowLabel("Number keys", "1 to 9 run the actions in order, and pick rows in a card.")
                }
                Toggle(isOn: $settings.haptics) {
                    RowLabel("Trackpad taps", "A light tap when the bar comes up and when an action runs.")
                }
            }
        }
    }
}

// MARK: - Actions

/// The order and the switches, under a picture of the bar as they make it.
struct ActionsPane: View {
    @Bindable private var settings = AppSettings.shared
    @State private var sample = BarPicture.Sample.sentence
    /// The row under the pointer: its button lights up in the picture.
    @State private var pointed: ActionKind?
    private static let radius: CGFloat = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BarPicture(sample: $sample, pointed: pointed)
            // The one list that must drag to reorder: a real List, not a grouped Form (which cannot move
            // rows). It is drawn as a form group, on the same fill and radius, so the panes read alike.
            List {
                ForEach(settings.order) { kind in
                    row(kind)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 38 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(Look.divider)
                        .listRowInsets(EdgeInsets(top: 7, leading: 10, bottom: 7, trailing: 12))
                }
                .onMove { from, to in settings.order.move(fromOffsets: from, toOffset: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            .lookCard(radius: Self.radius)
            HStack(spacing: 12) {
                Text("Drag to change the order. An action shows only when it fits what you select.").footnote()
                Spacer(minLength: 0)
                PillButton(title: "Restore Defaults") { withAnimation(Look.settle) { settings.resetActions() } }
                    .disabled(settings.actionsAreDefault)
            }
            .padding(.horizontal, 10)
        }
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.ground)
    }

    private func row(_ kind: ActionKind) -> some View {
        let on = !settings.disabled.contains(kind)
        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundStyle(pointed == kind ? Look.secondary : Look.tertiary)
                .accessibilityHidden(true)
            ActionGlyph(kind: kind)
                .frame(width: 30)
                .foregroundStyle(on ? Look.text : Look.tertiary)
            VStack(alignment: .leading, spacing: 1) {
                Text(kind.title).foregroundStyle(on ? Look.text : Look.secondary)
                Text(kind.detail).font(Look.font(11)).foregroundStyle(Look.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if kind == .addTasks, on, !Handoff.remindersAllowed {
                PillButton(title: "Allow Reminders") { Handoff.openRemindersSettings() }
            }
            Toggle(kind.title, isOn: settings.enabledBinding(for: kind))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { pointed = kind } else if pointed == kind { pointed = nil }
        }
        .contextMenu {
            Button("Move to Top") { move(kind, to: 0) }.disabled(settings.order.first == kind)
            Button("Move Up") { move(kind, by: -1) }.disabled(settings.order.first == kind)
            Button("Move Down") { move(kind, by: 1) }.disabled(settings.order.last == kind)
            Button("Move to Bottom") { move(kind, to: settings.order.count - 1) }.disabled(settings.order.last == kind)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(kind.detail)
        .accessibilityActions {
            Button("Move Up") { move(kind, by: -1) }
            Button("Move Down") { move(kind, by: 1) }
        }
    }

    private func move(_ kind: ActionKind, by delta: Int) {
        guard let index = settings.order.firstIndex(of: kind) else { return }
        move(kind, to: index + delta)
    }

    private func move(_ kind: ActionKind, to index: Int) {
        guard settings.order.indices.contains(index), let from = settings.order.firstIndex(of: kind) else { return }
        withAnimation(Look.settle) {
            settings.order.move(fromOffsets: IndexSet(integer: from), toOffset: index > from ? index + 1 : index)
        }
    }
}

/// The bar as it comes up over a sample, drawn by the same view and planned by the same rules as the real
/// one, with the user's order and switches.
struct BarPicture: View {
    enum Sample: String, CaseIterable, Identifiable {
        case sentence, word, link, amount, film, meeting
        var id: String { rawValue }
        var title: String { rawValue.capitalized }

        var text: String {
            switch self {
            case .sentence: "Wie geht es dir heute?"
            case .word: "serendipity"
            case .link: "https://example.com/?utm_source=mail"
            case .amount: "5 miles"
            case .film: "The Godfather"
            case .meeting: "Lunch with Maya on Thursday at 12:30"
            }
        }

        @MainActor fileprivate static let analyses: [Sample: TextAnalysis] = Dictionary(uniqueKeysWithValues: allCases.map { ($0, TextAnalysis($0.text)) })

        /// What Apple Intelligence reads in it, so the picture shows the buttons it adds.
        var topic: SelectionTopic? { self == .film ? .film : nil }
        var reading: SelectionReading? {
            self == .meeting ? .event(EventDraft(title: "Lunch with Maya", start: .distantPast, end: .distantPast, allDay: false, place: "")) : nil
        }
    }

    @Binding var sample: Sample
    let pointed: ActionKind?
    @State private var model = BarModel()
    private var settings = AppSettings.shared

    init(sample: Binding<Sample>, pointed: ActionKind?) {
        _sample = sample
        self.pointed = pointed
    }

    private var actions: [ActionKind] {
        guard let analysis = Sample.analyses[sample] else { return [] }
        return ActionPlanner.actions(order: settings.order, enabled: settings.enabledActions, analysis: analysis, editable: true, clipboardHasText: true,
                                     translates: analysis.language.map { settings.target(for: $0) != nil } ?? false, intelligence: true,
                                     topic: sample.topic, reading: sample.reading)
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                Group {
                    if model.actions.isEmpty {
                        Text("Nothing you have on fits this, so no bar comes up.").footnote().frame(height: BarMetrics.height)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            bar
                            bar.scaleEffect(0.8).frame(height: BarMetrics.height)
                        }
                    }
                }
                Text(sample.text)
                    .font(Look.font(15))
                    .foregroundStyle(Look.text)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Look.accent.opacity(0.5)))
            }
            .frame(maxWidth: .infinity)
            Picker("Sample", selection: $sample) {
                ForEach(Sample.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
        }
        .padding(14)
        .lookCard(radius: 12)
        .onAppear(perform: refresh)
        .onChange(of: actions) { withAnimation(Look.settle) { refresh() } }
        .onChange(of: pointed) { model.hovered = pointed }
        .animation(.easeOut(duration: 0.14), value: model.hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The bar for “\(sample.text)”: \(model.actions.map(\.title).joined(separator: ", "))")
    }

    private var bar: some View {
        BarRow(model: model) { _ in }
            .background(Capsule().fill(Look.ground))
            .overlay(Capsule().strokeBorder(Look.hairline, lineWidth: 1))
            .fixedSize()
    }

    private func refresh() {
        model.reduceMotion = Look.reduceMotion
        model.numberKeys = settings.numberKeys
        model.actions = actions
    }
}

// MARK: - Language & Search

struct LanguagePane: View {
    @Bindable private var settings = AppSettings.shared
    @State private var languages: [(code: String, name: String)] = []

    var body: some View {
        SettingsForm {
            Section {
                Picker(selection: $settings.translateTarget) {
                    Text("System Language (\(Translator.languageName(Locale.preferredLanguages.first ?? "en")))").tag("")
                    Divider()
                    choices(keeping: settings.translateTarget)
                } label: {
                    RowLabel("Translate into")
                }
                .tint(Look.text)
                Picker(selection: back) {
                    if let automatic = settings.automaticBack { Text("Automatic (\(Translator.languageName(automatic)))").tag(Self.automatic) }
                    Text("Nothing").tag("")
                    Divider()
                    choices(keeping: settings.translateBack ?? "")
                } label: {
                    RowLabel("\(Translator.languageName(settings.effectiveTarget)) text into", "So Translate works both ways.")
                }
                .tint(Look.text)
            } header: {
                Text("Translate").groupTitle()
            } footer: {
                Text("Runs on this Mac with Apple Translation. Each card can switch to any other language.").footnote()
            }
            Section {
                LabeledContent {
                    if Intelligence.isAvailable {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Look.accent)
                            Text("Ready").font(Look.font(12))
                        }
                        .accessibilityElement(children: .combine)
                    } else if Intelligence.status == .notEnabled {
                        PillButton(title: "Open System Settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") { NSWorkspace.shared.open(url) }
                        }
                    } else {
                        Text("Not available").font(Look.font(12)).foregroundStyle(Look.secondary)
                    }
                } label: {
                    RowLabel("Apple Intelligence", Intelligence.isAvailable
                             ? "Summarizes, explains, rewrites, proofreads and replies."
                             : Intelligence.statusMessage)
                }
                Toggle(isOn: $settings.readAhead) {
                    RowLabel("Read ahead", "Gets the next step ready while you look at the bar: a calendar entry, a contact, reminders, three replies, what an error means, or the point of a long passage.")
                }
                .disabled(!Intelligence.isAvailable)
            } header: {
                Text("Apple Intelligence").groupTitle()
            } footer: {
                Text("Runs on this Mac’s own model. Nothing you select leaves the Mac.").footnote()
            }
            Section {
                Picker(selection: $settings.engine) {
                    ForEach(SearchEngine.allCases) { Text($0.name).tag($0) }
                } label: {
                    RowLabel("Search with")
                }
                .tint(Look.text)
            } header: {
                Text("Search").groupTitle()
            }
        }
        .task { languages = await Translator.supportedTargets() }
    }

    private static let automatic = "automatic"

    /// The picker's value for "Automatic" is a word, since nothing set and "Nothing" are two different things.
    private var back: Binding<String> {
        .snapshot(settings.translateBack ?? (settings.automaticBack == nil ? "" : Self.automatic)) { [settings] value in
            settings.translateBack = value == Self.automatic ? nil : value
        }
    }

    @ViewBuilder private func choices(keeping code: String) -> some View {
        ForEach(languages, id: \.code) { Text($0.name).tag($0.code) }
        if !code.isEmpty, !languages.contains(where: { $0.code == code }) { Text(Translator.name(code)).tag(code) }
    }
}

// MARK: - Apps

struct AppsPane: View {
    private struct Row: Identifiable {
        let id: String
        let name: String
        let icon: NSImage
    }

    @Bindable private var settings = AppSettings.shared
    /// Rules for apps that are installed. A rule for an app that is not here stays saved and applies
    /// the day the app is installed, but a list of apps nobody has is only clutter.
    @State private var rows: [Row] = []

    /// Names for default rules whose app bundle states none.
    private static let knownNames: [String: String] = [
        "com.1password.1password": "1Password", "com.bitwarden.desktop": "Bitwarden",
        "com.googlecode.iterm2": "iTerm2", "com.mitchellh.ghostty": "Ghostty",
        "dev.warp.Warp": "Warp Preview", "dev.warp.Warp-Stable": "Warp", "com.apple.Terminal": "Terminal",
        "com.apple.keychainaccess": "Keychain Access", "com.apple.Passwords": "Passwords",
    ]

    var body: some View {
        SettingsForm {
            Section {
                if rows.isEmpty {
                    Text("No rules. Inkbar works the same in every app.").foregroundStyle(Look.secondary)
                }
                ForEach(rows) { row in
                    HStack(spacing: 10) {
                        Image(nsImage: row.icon).resizable().frame(width: 24, height: 24).accessibilityHidden(true)
                        Text(row.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Picker(row.name, selection: settings.ruleBinding(for: row.id)) {
                            ForEach(AppRule.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .tint(Look.text)
                        RemoveButton(label: "Remove rule for \(row.name)") { settings.rules[row.id] = nil }
                    }
                }
                HStack {
                    Spacer()
                    PillButton(title: "Add App…", action: addApp)
                }
            } header: {
                Text("Where the bar comes up").groupTitle()
            } footer: {
                Text("Everywhere else it follows the setting in Bar. The key is \(settings.triggerKey.title). Password fields are always skipped.\(hiddenNote)").footnote()
            }
            Section {
                Toggle(isOn: $settings.copyFallback) {
                    RowLabel("Apps that hide their text", "Some apps do not tell other apps what is selected. Inkbar then copies the selection for a moment and puts your clipboard back exactly as it was.")
                }
                if settings.copyFallback, !Clipboard.readsFreely {
                    LabeledContent {
                        PillButton(title: "Open System Settings") { Clipboard.openAccessSettings() }
                    } label: {
                        RowLabel("Off until macOS allows it", "Your clipboard is protected. This works once Inkbar is set to Allow under Paste from Other Apps.")
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: settings.rules) { withAnimation(Look.settle) { refresh() } }
    }

    /// Asks for names and icons once per change, not every time the pane draws.
    private func refresh() {
        rows = settings.rules.keys.compactMap { id in
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
            let bundle = Bundle(url: url)
            let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? Self.knownNames[id] ?? id
            return Row(id: id, name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var hiddenNote: String {
        settings.rules.count > rows.count ? " Rules for apps you have not installed are kept." : ""
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose an app. The bar stays away there until you pick another rule."
        let add: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK else { return }
            for url in panel.urls {
                if let id = Bundle(url: url)?.bundleIdentifier, settings.rules[id] == nil { settings.rules[id] = .never }
            }
        }
        if let window = NSApp.keyWindow { panel.beginSheetModal(for: window, completionHandler: add) } else { add(panel.runModal()) }
    }
}

private struct RemoveButton: View {
    let label: String
    let action: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle").foregroundStyle(hovering ? Look.text : Look.secondary).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Remove rule")
        .accessibilityLabel(label)
    }
}

// MARK: - General

struct GeneralPane: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        SettingsForm {
            Section {
                Toggle(isOn: $settings.paused) {
                    RowLabel("Pause Inkbar", settings.focusPaused ? "A Focus filter is pausing Inkbar right now." : "No bar comes up until you turn this off.")
                }
            }
            Section {
                LoginItemRow()
                Toggle(isOn: $settings.showMenuBarIcon) {
                    RowLabel("Show menu bar icon", settings.showMenuBarIcon ? nil : "Open Inkbar again from Spotlight or Finder to come back here.")
                }
            }
        }
    }
}
