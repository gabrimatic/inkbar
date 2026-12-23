import SwiftUI

/// Callbacks from the bar's views to the controller.
struct BarHandlers {
    var perform: @MainActor (ActionKind) -> Void = { _ in }
    var copy: @MainActor (String) -> Void = { _ in }
    /// The open card's main button.
    var confirm: @MainActor () -> Void = {}
    /// The open card's row at this index.
    var pick: @MainActor (Int) -> Void = { _ in }
    var back: @MainActor () -> Void = {}
    var close: @MainActor () -> Void = {}
    var translateInto: @MainActor (String) -> Void = { _ in }
    var translated: @MainActor (Translator.Outcome) -> Void = { _ in }
    var openTranslationSettings: @MainActor () -> Void = {}
    /// The open card is this tall.
    var sized: @MainActor (CGFloat) -> Void = { _ in }
}

/// An action's glyph: an SF Symbol at one regular weight, so no icon looks heavier than its
/// neighbours, or a short Plex wordmark where no symbol fits.
struct ActionGlyph: View {
    let kind: ActionKind
    var size: CGFloat = 14

    var body: some View {
        Group {
            if let word = kind.wordmark {
                // Plex at the symbols' own weight, as tall as their capitals, with no box:
                // the name reads as a name, and no glyph in the row is heavier than its neighbours.
                Text(word)
                    .font(Look.font(size * 0.82))
                    .tracking(-0.2)
                    .fixedSize()
            } else {
                Image(systemName: kind.symbol)
                    .font(.system(size: size, weight: .regular))
                    .symbolRenderingMode(.monochrome)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The boxed number that marks a key shortcut.
struct NumberBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(Look.font(10, .medium))
            .foregroundStyle(Look.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Look.hairline, lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// Glass surface that falls back to a solid one when Reduce Transparency is on.
struct BarSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let model: BarModel

    func body(content: Content) -> some View {
        if model.reduceTransparency {
            content
                .background(shape.fill(Look.ground))
                .overlay(shape.strokeBorder(model.increaseContrast ? Look.text.opacity(0.7) : Look.hairline, lineWidth: model.increaseContrast ? 1.5 : 1))
                .shadow(color: .black.opacity(0.22), radius: 9, y: 3)
        } else {
            // The border goes on the content, so the glass draws it in its own layer.
            content
                .overlay {
                    if model.increaseContrast {
                        shape.strokeBorder(Look.text.opacity(0.7), lineWidth: 1.5)
                    }
                }
                .glassEffect(.regular, in: shape)
        }
    }
}

private extension View {
    /// Pins a surface in the panel by the edge that faces the selection, whatever its size becomes, and
    /// keeps it inside the panel's width.
    func pinned(_ pin: BarLayout.Pin, in width: CGFloat) -> some View {
        alignmentGuide(.leading) { d in
            let half = d.width / 2, least = half + BarMetrics.margin
            return half - min(max(pin.x, least), max(least, width - least))
        }
        .alignmentGuide(.top) { d in pin.side == .above ? d.height - pin.y : -pin.y }
    }
}

struct BarRootView: View {
    let model: BarModel
    let handlers: BarHandlers

    var body: some View {
        GlassEffectContainer(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Color.clear
                if let note = model.note, model.card == nil, model.feedback == nil {
                    NoteView(note: note, model: model) { handlers.copy(note.copy) }
                        .pinned(model.layout.note, in: model.layout.width)
                        .transition(.opacity)
                }
                surface
                    .id(model.layout.surface.side)
                    .pinned(model.layout.surface, in: model.layout.width)
                    .transition(.opacity)
                if let hint {
                    HintView(text: hint.kind.title, shortcut: model.shortcut(for: hint.kind))
                        .pinned(hint.pin, in: model.layout.width)
                        .transition(.opacity)
                }
            }
        }
        .animation(.easeOut(duration: model.reduceMotion ? 0.08 : 0.14), value: model.hovered)
        .opacity(model.appeared ? 1 : 0)
        .environment(\.controlActiveState, .active)
    }

    /// The bar and whatever it turns into. One surface that changes its size, so a card grows out of the bar.
    private var surface: some View {
        // Round ends for the bar, the Mac's own corners for a card.
        let shape = RoundedRectangle(cornerRadius: model.card == nil ? BarMetrics.height / 2 : BarMetrics.cardRadius,
                                     style: model.card == nil ? .circular : .continuous)
        let swap: AnyTransition = model.reduceMotion ? .opacity : AnyTransition(.blurReplace)
        // Old and new content share the edge that stays put, so the buttons do not travel as a card opens.
        return ZStack(alignment: model.layout.surface.side == .above ? .bottom : .top) {
            if let card = model.card {
                CardView(card: card, model: model, handlers: handlers)
                    .id(card.identity)
                    .transition(swap)
            } else if let feedback = model.feedback {
                FeedbackView(text: feedback, isError: model.feedbackIsError).transition(swap)
            } else {
                BarRow(model: model, perform: handlers.perform).transition(swap)
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
            if model.card != nil { handlers.sized(height) }
        }
        .clipShape(shape)
        .modifier(BarSurface(shape: shape, model: model))
        .scaleEffect(model.appeared || model.reduceMotion ? 1 : 0.88, anchor: model.layout.surface.side == .above ? .bottom : .top)
    }

    private var hint: (kind: ActionKind, pin: BarLayout.Pin)? {
        guard let kind = model.hovered, model.card == nil, model.feedback == nil, let index = model.actions.firstIndex(of: kind) else { return nil }
        var pin = model.layout.hint
        pin.x = model.layout.surface.x - BarMetrics.rowWidth(model.actions.count) / 2 + BarMetrics.buttonCentre(index)
        return (kind, pin)
    }
}

// MARK: The row

/// The buttons, with one highlight that slides to the button under the pointer. The bar and the picture
/// of it in Settings are the same view.
struct BarRow: View {
    let model: BarModel
    let perform: @MainActor (ActionKind) -> Void

    private var index: Int? { model.hovered.flatMap(model.actions.firstIndex(of:)) }

    var body: some View {
        HStack(spacing: BarMetrics.spacing) {
            ForEach(model.actions) { kind in
                Button { perform(kind) } label: { ActionGlyph(kind: kind) }
                    .buttonStyle(BarButtonStyle(reduceMotion: model.reduceMotion))
                    .accessibilityLabel(kind.title)
                    .accessibilityHint(model.shortcut(for: kind).map { "\(kind.detail) Shortcut: \($0)." } ?? kind.detail)
                    .transition(model.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .background(alignment: .leading) {
            Capsule()
                .fill(Look.accent.opacity(index == nil ? 0 : 0.5))
                .frame(width: BarMetrics.button.width, height: BarMetrics.button.height)
                .offset(x: CGFloat(index ?? lastIndex) * (BarMetrics.button.width + BarMetrics.spacing))
        }
        // One area for the whole row: between two buttons the highlight never blinks.
        .contentShape(Rectangle())
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let point):
                let at = min(max(BarMetrics.buttonIndex(at: point.x), 0), model.actions.count - 1)
                let kind = model.actions.indices.contains(at) ? model.actions[at] : nil
                if model.hovered != kind { model.hovered = kind }
                lastIndex = at
            case .ended:
                model.hovered = nil
            }
        }
        .padding(BarMetrics.inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inkbar actions")
    }

    /// Where the highlight fades out, so it does not run back to the first button.
    @State private var lastIndex = 0
}

private struct BarButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Look.text)
            .frame(width: BarMetrics.button.width, height: BarMetrics.button.height)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A word in place of the buttons: what just happened, or what went wrong.
private struct FeedbackView: View {
    let text: String
    let isError: Bool

    var body: some View {
        // A word does the work; the mark is a plain outline. Only a real error takes colour.
        HStack(spacing: 7) {
            Image(systemName: isError ? "exclamationmark.circle" : "checkmark.circle")
                .foregroundStyle(isError ? Color(nsColor: .systemRed) : Look.text)
                .accessibilityHidden(true)
            Text(text).foregroundStyle(Look.text)
        }
        .font(Look.font(13))
        .padding(.horizontal, 14)
        .frame(height: BarMetrics.height)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Beside the row

/// The answer to a sum or an amount, or what reading ahead wrote, on its own glass so the row of buttons
/// never moves. A click copies it.
private struct NoteView: View {
    let note: BarModel.Note
    let model: BarModel
    let copy: @MainActor () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: copy) {
            WrapAt(width: BarMetrics.noteWidth - 26) {
                Text(note.text)
                    .font(Look.font(13))
                    .foregroundStyle(Look.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(6)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .background(shape.fill(Look.fill.opacity(hovering ? 1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .directed(by: note.text)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .clipShape(shape)
        .modifier(BarSurface(shape: shape, model: model))
        .accessibilityLabel(note.text)
        .accessibilityHint("Copies this.")
    }
}

/// Lays text out as wide as it needs, up to a width where it wraps, and as tall as the wrapped lines are.
/// `fixedSize` measures the height before the wrap, which cuts long text off.
private struct WrapAt: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        return text.sizeThatFits(ProposedViewSize(width: min(text.sizeThatFits(.unspecified).width, width), height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The hover label beside the bar: a button's name and its number.
private struct HintView: View {
    let text: String
    let shortcut: Int?

    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(Look.font(12)).foregroundStyle(Look.text)
            if let shortcut { NumberBadge(number: shortcut) }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        // A hover label is not interactive, so it is flat: the ground and a hairline, no glass.
        .background(Capsule().fill(Look.ground))
        .overlay(Capsule().strokeBorder(Look.hairline, lineWidth: 1))
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Sets text that reads from right to left on the right, by its first strong letter, the way every
    /// text view on the Mac does.
    func directed(by text: String) -> some View {
        environment(\.layoutDirection, TextAnalysis.isRightToLeft(text) ? .rightToLeft : .leftToRight)
    }
}
