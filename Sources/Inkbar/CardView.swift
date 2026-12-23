import SwiftUI
import Translation

/// The icon column of a card: the way back and every row's icon share it. It is as wide as the widest
/// symbol (the ABC of UPPERCASE), and each symbol is centred in it, so the titles line up.
private let iconColumn: CGFloat = 28

/// What one action opens: a title with the way back and out, the answer, and the buttons for it.
struct CardView: View {
    let card: BarModel.Card
    let model: BarModel
    let handlers: BarHandlers

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            content
        }
        .padding(BarMetrics.cardPadding)
        .frame(width: BarMetrics.cardWidth, alignment: .leading)
        .translationTask(model.translationConfig) { session in
            // SwiftUI hands the session to this task alone and never shares it.
            nonisolated(unsafe) let session = session
            let outcome = await Translator.translate(model.selectedText, with: session,
                                                     source: model.translationSource, target: model.translationTarget)
            handlers.translated(outcome)
        }
    }

    // MARK: Header

    private var title: String {
        switch card {
        case .translation: "Translate"
        case .calculation: "Calculate"
        case .conversion: "Convert"
        case .count: "Count"
        case .changeCase: "Change Case"
        case .writing(let task?, _, _, _): task.title
        case .writing(nil, _, _, _): "Apple Intelligence"
        case .choices(let task): task == .reply ? "Replies" : "Rewrite"
        case .event: ActionKind.addEvent.title
        case .contact: ActionKind.addContact.title
        case .tasks, .remindersOff: ActionKind.addTasks.title
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            CircleButton(symbol: "chevron.left", label: "Back", action: handlers.back)
                .frame(width: iconColumn)
            if case .translation(let outcome?) = card {
                LanguageMenu(outcome: outcome, languages: model.languages, choose: handlers.translateInto)
            } else {
                Text(title)
                    .font(Look.font(13, .medium))
                    .foregroundStyle(Look.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            CircleButton(symbol: "xmark", label: "Close", action: handlers.close)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        switch card {
        case .translation(nil):
            working("Translating on this Mac…")
        case .translation(let outcome?):
            translation(outcome)
        case .calculation(let expression, let result):
            answer(expression, "= \(result)")
        case .conversion(let conversion):
            answer(conversion.place.map { "\(conversion.source) in \($0)" } ?? conversion.source, conversion.result)
        case .count(let words, let characters, let lines):
            HStack(spacing: 0) {
                ForEach(BarModel.countParts(words: words, characters: characters, lines: lines), id: \.label) { part in
                    stat(part.value, part.label)
                }
            }
            buttons
        case .changeCase:
            rows(TextAnalysis.Case.allCases.map { ($0.title, $0.symbol) })
            footnote(model.editable ? "Replaces the selected text." : "Copies the changed text.")
        case .choices:
            readyChoices
        case .event(let draft):
            VStack(alignment: .leading, spacing: 8) {
                detail("text.alignleft", draft.title)
                detail("clock", draft.when)
                if !draft.place.isEmpty { detail("mappin", draft.place) }
            }
            buttons(confirm: "Add")
        case .contact(let draft):
            VStack(alignment: .leading, spacing: 8) {
                detail("person", draft.name)
                if !draft.work.isEmpty { detail("building.2", draft.work) }
                ForEach(draft.emails, id: \.self) { detail("envelope", $0) }
                ForEach(draft.phones, id: \.self) { detail("phone", $0) }
            }
            buttons(confirm: "Add")
        case .tasks(let list):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(list.enumerated()), id: \.offset) { detail("circle", $0.element) }
            }
            buttons(confirm: list.count == 1 ? "Add" : "Add \(list.count)")
        case .remindersOff:
            message("Reminders is switched off for Inkbar in System Settings. Turn it on there, then add the tasks.")
            onlyButton("Open System Settings")
        case .writing(nil, _, _, _):
            rows(model.writingTasks.map { ($0.title, $0.symbol) })
            footnote("Runs on this Mac. Nothing is sent anywhere.")
        case .writing(let task?, let text, let done, let error):
            writing(task, text, done, error)
        }
    }

    @ViewBuilder private func writing(_ task: WritingTask, _ text: String, _ done: Bool, _ error: String?) -> some View {
        if let error {
            message(error)
            if model.writingNeedsSettings { onlyButton("Open System Settings") }
        } else if done, task == .fixGrammar, ProofDiff.same(model.selectedText, text) {
            message("No mistakes found.")
        } else if text.isEmpty {
            working("Writing on this Mac…")
        } else {
            result(done && task == .fixGrammar ? ProofDiff.marked(from: model.selectedText, to: text) : AttributedString(text), text, follows: !done)
            if done { buttons } else { working("Writing…", height: 26) }
        }
    }

    @ViewBuilder private var readyChoices: some View {
        if let error = model.choicesError {
            message(error)
            if model.writingNeedsSettings { onlyButton("Open System Settings") }
        } else {
            if !model.choices.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(model.choices.enumerated()), id: \.element.id) { index, choice in
                        CardRow(index: index, symbol: choice.symbol, model: model, enabled: model.choicesDone, pick: handlers.pick) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(choice.label).font(Look.font(11)).foregroundStyle(Look.secondary)
                                Text(choice.text)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(5)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .directed(by: choice.text)
                            }
                        }
                        .accessibilityLabel("\(choice.label): \(choice.text)")
                    }
                }
                .padding(.horizontal, -CardRow<EmptyView>.inset)
            }
            if model.choicesDone { footnote(model.editable ? "Replaces the selected text." : "Copies the one you pick.") } else { working("Writing on this Mac…", height: 26) }
        }
    }

    @ViewBuilder private func translation(_ outcome: Translator.Outcome) -> some View {
        switch outcome {
        case .translated(let text, _, _):
            result(AttributedString(text), text)
            buttons
        case .needsDownload(let source, let target):
            message("\(Translator.languageName(source)) to \(Translator.languageName(target)) needs a one-time download. It stays on this Mac.")
            HStack(spacing: 6) {
                Spacer()
                CardButton(title: "Language Settings", action: handlers.openTranslationSettings)
                CardButton(title: "Download", key: returnKey, prominent: true, action: handlers.confirm)
            }
        case .sameLanguage(let code):
            message("This is already in \(Translator.languageName(code)). Pick another language above.")
        case .unsupported(let source, let target):
            message("Apple Translation cannot translate \(Translator.languageName(source)) to \(Translator.languageName(target)) yet. Pick another language above.")
        case .undetected:
            message("Inkbar could not tell which language this is.")
        case .failed(let reason):
            message(reason)
            HStack {
                Spacer()
                CardButton(title: "Language Settings", action: handlers.openTranslationSettings)
            }
        }
    }

    // MARK: Pieces

    private var returnKey: String? { model.keysLive ? "↩" : nil }

    /// Copy, and Replace where the text can be edited. Each shows the key that presses it.
    private var buttons: some View {
        HStack(spacing: 6) {
            Spacer()
            if let text = model.cardText {
                let replaces = model.cardReplacement != nil
                CardButton(title: "Copy", key: model.keysLive ? (replaces ? "⌘C" : "↩") : nil, prominent: !replaces) { handlers.copy(text) }
                if replaces { CardButton(title: "Replace", key: returnKey, prominent: true, action: handlers.confirm) }
            }
        }
    }

    private func buttons(confirm title: String) -> some View {
        HStack(spacing: 6) {
            Spacer()
            if let text = model.cardText { CardButton(title: "Copy", key: model.keysLive ? "⌘C" : nil) { handlers.copy(text) } }
            CardButton(title: title, key: returnKey, prominent: true, action: handlers.confirm)
        }
    }

    private func onlyButton(_ title: String) -> some View {
        HStack {
            Spacer()
            CardButton(title: title, key: returnKey, prominent: true, action: handlers.confirm)
        }
    }

    private func rows(_ items: [(title: String, symbol: String)]) -> some View {
        VStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                CardRow(index: index, symbol: item.symbol, model: model, pick: handlers.pick) { Text(item.title) }
                    .accessibilityLabel(item.title)
            }
        }
        // The rows pad their content by their highlight; pull them out so the icons and titles line up
        // with the header while the highlight still reaches past them.
        .padding(.horizontal, -CardRow<EmptyView>.inset)
    }

    private func working(_ text: String, height: CGFloat = 44) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(Look.secondary)
        }
        .font(Look.font(13))
        .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func answer(_ question: String, _ answer: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(question)
                .font(Look.font(12))
                .foregroundStyle(Look.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(answer)
                .font(Look.font(24, .light))
                .foregroundStyle(Look.text)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .accessibilityElement(children: .combine)
        buttons
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(Look.font(22, .light)).foregroundStyle(Look.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(Look.font(11)).foregroundStyle(Look.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .frame(width: iconColumn)
                .foregroundStyle(Look.secondary)
                .accessibilityHidden(true)
            Text(text)
                .font(Look.font(13))
                .foregroundStyle(Look.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .directed(by: text)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(Look.font(13))
            .foregroundStyle(Look.text)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func footnote(_ text: String) -> some View {
        Text(text).font(Look.font(11)).foregroundStyle(Look.secondary)
    }

    // MARK: A long answer

    private static let resultFontSize: CGFloat = 14
    static let tallestResult: CGFloat = 220

    /// The text at its own height, capped so a long one scrolls instead of growing off the screen. While it
    /// is being written the end stays in view.
    private func result(_ styled: AttributedString, _ plain: String, follows: Bool = false) -> some View {
        ScrollView {
            Text(styled)
                .font(Look.font(Self.resultFontSize))
                .foregroundStyle(Look.text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .directed(by: plain)
        .defaultScrollAnchor(follows ? .bottom : .top)
        .scrollBounceBehavior(.basedOnSize)
        .fadesScrollEdges()
        .frame(height: Self.height(of: plain))
        .accessibilityLabel(plain)
    }

    static func height(of text: String) -> CGFloat {
        let width = BarMetrics.cardWidth - 2 * BarMetrics.cardPadding - 4
        let bounds = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: Look.nsFont(resultFontSize)])
        return min(ceil(bounds.height) + 4, tallestResult)
    }
}

/// One choice in a card, with its number key. The pointer and the arrow keys share one highlight.
private struct CardRow<Label: View>: View {
    /// Side padding between the highlight and the content.
    static var inset: CGFloat { 8 }
    let index: Int
    let symbol: String
    let model: BarModel
    var enabled = true
    let pick: @MainActor (Int) -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button { pick(index) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: iconColumn)
                    .foregroundStyle(Look.secondary)
                    .accessibilityHidden(true)
                label.font(Look.font(13)).foregroundStyle(Look.text)
                Spacer(minLength: 0)
                if enabled, model.numberKeys { NumberBadge(number: index + 1) }
            }
            .padding(.horizontal, Self.inset)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: BarMetrics.rowRadius, style: .continuous)
                .fill(Look.accent.opacity(model.highlighted == index && enabled ? 0.34 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .disabled(!enabled)
        .onHover { inside in
            if inside { model.highlighted = index } else if model.highlighted == index { model.highlighted = nil }
        }
        .animation(.easeOut(duration: 0.12), value: model.highlighted)
        .accessibilityHint(model.numberKeys && enabled ? "Shortcut: \(index + 1)." : "")
        .accessibilityAddTraits(model.highlighted == index ? .isSelected : [])
    }
}

private struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A card's button, with the key that presses it.
private struct CardButton: View {
    let title: String
    var key: String?
    var prominent = false
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if let key { Text(key).font(.system(size: 11)).opacity(0.65) }
            }
        }
        .buttonStyle(PillButtonStyle(prominent: prominent))
        .accessibilityLabel(title)
        .accessibilityHint(key.map { $0 == "↩" ? "Shortcut: Return." : "Shortcut: Command-C." } ?? "")
    }
}

private struct CircleButton: View {
    let symbol: String
    let label: String
    let action: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Look.fill.opacity(hovering ? 1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(RowPressStyle())
        .foregroundStyle(hovering ? Look.text : Look.secondary)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(label)
    }
}

/// The translation card's title: from which language into which, and a menu to pick another one.
private struct LanguageMenu: View {
    let outcome: Translator.Outcome
    let languages: [(code: String, name: String)]
    let choose: @MainActor (String) -> Void
    @State private var hovering = false

    private var title: String {
        switch outcome {
        case .translated(_, let source, let target), .needsDownload(let source, let target), .unsupported(let source, let target):
            "\(Translator.languageName(source)) → \(Translator.languageName(target))"
        case .sameLanguage(let code): "\(Translator.languageName(code)) → …"
        case .undetected, .failed: "Translate"
        }
    }

    var body: some View {
        if languages.isEmpty || outcome == .undetected {
            Text(title).font(Look.font(13, .medium)).foregroundStyle(Look.text).lineLimit(1)
        } else {
            Menu {
                Section("Translate into") {
                    ForEach(languages, id: \.code) { language in Button(language.name) { choose(language.code) } }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(title).font(Look.font(13, .medium)).foregroundStyle(Look.text).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Look.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Capsule().fill(Look.fill.opacity(hovering ? 1 : 0)))
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.leading, -8)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .accessibilityLabel(title)
            .accessibilityHint("Picks another language.")
        }
    }
}

/// Fades the top and bottom edge of a scroll view while there is more text beyond it, so a result
/// taller than its card reads as scrollable instead of cut off. Nothing fades when it all fits.
private struct ScrollEdgeFade: ViewModifier {
    static let depth: CGFloat = 18
    @State private var moreAbove = false
    @State private var moreBelow = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: [Bool].self) { g in
                let top = g.contentOffset.y + g.contentInsets.top
                let bottom = g.contentSize.height - (g.contentOffset.y + g.containerSize.height - g.contentInsets.bottom)
                return [top > 1, bottom > 1]
            } action: { _, edges in
                moreAbove = edges[0]
                moreBelow = edges[1]
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(moreAbove ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.depth)
                    Rectangle()
                    LinearGradient(colors: [.black, .black.opacity(moreBelow ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.depth)
                }
            }
            .animation(.easeOut(duration: 0.15), value: moreAbove)
            .animation(.easeOut(duration: 0.15), value: moreBelow)
    }
}

private extension View {
    func fadesScrollEdges() -> some View { modifier(ScrollEdgeFade()) }
}
