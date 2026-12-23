import AppKit
import Observation
import Translation

/// The sizes of the bar, in one place: the views draw with them and the controller places by them.
enum BarMetrics {
    static let button = CGSize(width: 32, height: 30)
    static let spacing: CGFloat = 2
    static let inset: CGFloat = 4
    static let height = button.height + 2 * inset
    static let cardWidth: CGFloat = 340
    static let cardPadding: CGFloat = 14
    static let cardRadius: CGFloat = 20
    static let rowRadius: CGFloat = 8
    /// Clear space between two surfaces: the bar and its hint, its note, or the selection.
    static let gap: CGFloat = 8
    /// Room for a surface's shadow at the edge of the panel.
    static let margin: CGFloat = 24
    static let noteWidth: CGFloat = 300

    static func rowWidth(_ count: Int) -> CGFloat {
        CGFloat(count) * (button.width + spacing) - spacing + 2 * inset
    }

    /// The middle of a button, from the left end of the row.
    static func buttonCentre(_ index: Int) -> CGFloat {
        inset + CGFloat(index) * (button.width + spacing) + button.width / 2
    }

    static func buttonIndex(at x: CGFloat) -> Int { Int((x / (button.width + spacing)).rounded(.down)) }
}

/// Where everything is in the panel, y down. Each surface is pinned by the edge that must not move.
struct BarLayout: Equatable {
    struct Pin: Equatable {
        var side = Placement.Side.above
        var x: CGFloat = 0
        var y: CGFloat = 0
    }

    var width: CGFloat = 0
    /// The bar, its card or its word of feedback.
    var surface = Pin()
    var note = Pin()
    /// The hint's side and edge. Its x follows the button.
    var hint = Pin()
}

/// What the bar shows. The controller owns it; SwiftUI only reads it.
@MainActor @Observable
final class BarModel {
    enum Card: Equatable {
        /// Nil while translating.
        case translation(Translator.Outcome?)
        case calculation(expression: String, result: String)
        case conversion(Conversion)
        case count(words: Int, characters: Int, lines: Int)
        case changeCase
        /// Nil task: the list of writing actions. Otherwise the streamed result so far.
        case writing(task: WritingTask?, text: String, done: Bool, error: String?)
        /// Three answers at once: Reply or Rewrite.
        case choices(WritingTask)
        case event(EventDraft)
        case contact(ContactDraft)
        case tasks([String])
        /// Reminders is switched off for Inkbar.
        case remindersOff

        /// The same while a card only fills in, so its content changes in place instead of being swapped.
        var identity: String {
            switch self {
            case .translation(nil): "translating"
            case .translation: "translation"
            case .calculation: "calculation"
            case .conversion: "conversion"
            case .count: "count"
            case .changeCase: "case"
            case .writing(let task, _, _, _): "writing.\(task?.rawValue ?? "list")"
            case .choices(let task): "choices.\(task.rawValue)"
            case .event: "event"
            case .contact: "contact"
            case .tasks: "tasks"
            case .remindersOff: "reminders"
            }
        }

        /// About how tall the card becomes for a selection, to choose the side it opens on.
        @MainActor func likelyHeight(for text: String) -> CGFloat {
            switch self {
            // A translation is about as long as the text, give or take a line.
            case .translation: 120 + min(CardView.height(of: text) + 20, CardView.tallestResult)
            case .choices, .writing: 300
            case .event, .contact, .tasks: 220
            case .changeCase: 200
            case .calculation, .conversion, .count, .remindersOff: 150
            }
        }
    }

    /// A line beside the bar. A click copies `copy`.
    struct Note: Equatable {
        var text: String
        var copy: String
        /// Room to keep for it: more while it is still being written, so it never has to change places.
        var room: CGFloat

        /// The answer to a sum or an amount, whole at once.
        static func answer(_ text: String, copy: String) -> Note { Note(text: text, copy: copy, room: 34) }
        /// What reading ahead has written so far.
        static func written(_ text: String) -> Note { Note(text: text, copy: text, room: 120) }
    }

    var actions: [ActionKind] = []
    var card: Card?
    /// The button under the pointer, or the one a number key just ran.
    var hovered: ActionKind?
    /// The row of the open card under the pointer or the arrow keys.
    var highlighted: Int?
    /// A short confirmation such as "Copied", shown in place of the buttons.
    var feedback: String?
    var feedbackIsError = false
    var editable = false
    var layout = BarLayout()
    var appeared = false
    /// Number keys are on in Settings and the key tap is live, so a number shown is a key that works.
    var numberKeys = true
    /// The key tap is live: Return and Command-C work in cards.
    var keysLive = false
    /// Writing actions that fit the selection, in the order the card lists them.
    var writingTasks: [WritingTask] = []
    /// The answer to a sum or an amount, or what reading ahead wrote.
    var note: Note?
    /// The answers in the choices card. They can be ready before the card opens.
    var choices: [ReadyChoice] = []
    var choicesDone = false
    var choicesError: String?

    // Accessibility display options, read when the bar opens.
    var reduceMotion = false
    var reduceTransparency = false
    var increaseContrast = false

    /// Set to start SwiftUI's translationTask, which can show the system download prompt.
    var translationConfig: TranslationSession.Configuration?
    var translationSource = ""
    var translationTarget = ""
    var selectedText = ""
    /// Languages the translation card offers besides the one it used.
    var languages: [(code: String, name: String)] = []
    /// The writing card's error is "Apple Intelligence is off": it offers the button to its pane.
    var writingNeedsSettings = false

    func readDisplayOptions() {
        let ws = NSWorkspace.shared
        reduceMotion = Look.reduceMotion
        reduceTransparency = ws.accessibilityDisplayShouldReduceTransparency
        increaseContrast = ws.accessibilityDisplayShouldIncreaseContrast
    }

    func reset() {
        actions = []
        card = nil
        hovered = nil
        highlighted = nil
        feedback = nil
        feedbackIsError = false
        appeared = false
        translationConfig = nil
        translationSource = ""
        translationTarget = ""
        selectedText = ""
        writingTasks = []
        writingNeedsSettings = false
        note = nil
        forgetChoices()
    }

    func forgetChoices() {
        choices = []
        choicesDone = false
        choicesError = nil
    }

    /// Rows in the open card that number and arrow keys pick, in order.
    var rowCount: Int {
        switch card {
        case .changeCase?: TextAnalysis.Case.allCases.count
        case .writing(nil, _, _, _)?: writingTasks.count
        case .choices?: choicesDone ? choices.count : 0
        default: 0
        }
    }

    /// What Copy and Command-C take from the open card, exactly as the card shows it.
    var cardText: String? {
        switch card {
        case .translation(.translated(let text, _, _)?)?: text
        case .calculation(_, let result)?: result
        case .conversion(let conversion)?: conversion.result
        case .count(let words, let characters, let lines)?: Self.countSummary(words: words, characters: characters, lines: lines)
        case .writing(let task?, let text, true, nil)? where !text.isEmpty:
            task == .fixGrammar && ProofDiff.same(selectedText, text) ? nil : text
        case .event(let draft)?: draft.summary
        case .contact(let draft)?: draft.summary
        case .tasks(let list)?: list.map { "- \($0)" }.joined(separator: "\n")
        default: nil
        }
    }

    /// What Replace puts in the selection's place. Nil when the text cannot be edited or the card's
    /// answer is not a new version of it.
    var cardReplacement: String? {
        guard editable else { return nil }
        switch card {
        case .translation?, .calculation?, .conversion?: return cardText
        case .writing(let task?, _, _, _)? where task.replaces: return cardText
        default: return nil
        }
    }

    /// The number shown for an action, 1 to 9, or nil past nine.
    func shortcut(for kind: ActionKind) -> Int? {
        guard numberKeys, let index = actions.firstIndex(of: kind), index < 9 else { return nil }
        return index + 1
    }

    /// The Count card's three figures with their labels ("1,234 words", "1 word").
    nonisolated static func countParts(words: Int, characters: Int, lines: Int) -> [(value: String, label: String)] {
        [(words.formatted(), words == 1 ? "word" : "words"),
         (characters.formatted(), characters == 1 ? "character" : "characters"),
         (lines.formatted(), lines == 1 ? "line" : "lines")]
    }

    nonisolated static func countSummary(words: Int, characters: Int, lines: Int) -> String {
        countParts(words: words, characters: characters, lines: lines).map { "\($0.value) \($0.label)" }.joined(separator: ", ")
    }
}
