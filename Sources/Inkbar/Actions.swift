import Foundation

/// Every action the bar can show. The raw value is the stored id, so never rename one.
enum ActionKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case openURL, email, call, maps, calculate
    case copy, search, translate, define
    case pasteClean, cleanCopy
    case letterboxd, imdb
    case changeCase, count
    case intelligence
    case shop, amazon, wikipedia, goodreads, appleMusic
    case addEvent, addContact, addTasks, replies
    case convert

    var id: String { rawValue }

    static let defaultOrder: [ActionKind] = [
        .openURL, .email, .call, .maps, .calculate, .convert,
        .copy, .search, .translate, .intelligence, .define,
        .pasteClean, .cleanCopy, .changeCase, .count,
        // Last, so the ones Apple Intelligence adds a moment later never move a button under the pointer.
        .letterboxd, .imdb, .shop, .amazon, .wikipedia, .goodreads, .appleMusic,
        .addEvent, .addContact, .addTasks, .replies,
    ]

    /// The actions Apple Intelligence can add once it knows what the selection names.
    static let topicActions: Set<ActionKind> = [.maps, .letterboxd, .imdb, .shop, .amazon, .wikipedia, .goodreads, .appleMusic]

    var title: String {
        switch self {
        case .openURL: return "Open Link"
        case .email: return "New Email"
        case .call: return "Call"
        case .maps: return "Show in Maps"
        case .calculate: return "Calculate"
        case .convert: return "Convert"
        case .copy: return "Copy"
        case .search: return "Search"
        case .translate: return "Translate"
        case .define: return "Look Up"
        case .pasteClean: return "Paste Clean"
        case .cleanCopy: return "Clean Copy"
        case .letterboxd: return "Letterboxd"
        case .imdb: return "IMDb"
        case .changeCase: return "Change Case"
        case .intelligence: return "Apple Intelligence"
        case .count: return "Count"
        case .shop: return "Shop"
        case .amazon: return "Amazon"
        case .wikipedia: return "Wikipedia"
        case .goodreads: return "Goodreads"
        case .appleMusic: return "Apple Music"
        case .addEvent: return "Add to Calendar"
        case .addContact: return "Add Contact"
        case .addTasks: return "Add to Reminders"
        case .replies: return "Ready Replies"
        }
    }

    var symbol: String {
        switch self {
        case .openURL: return "link"
        case .email: return "envelope"
        case .call: return "phone"
        case .maps: return "map"
        case .calculate: return "equal.circle"
        case .convert: return "arrow.left.arrow.right"
        case .copy: return "doc.on.doc"
        case .search: return "magnifyingglass"
        case .translate: return "character.bubble"
        case .define: return "character.book.closed"
        case .pasteClean: return "list.clipboard"
        case .cleanCopy: return "text.badge.checkmark"
        case .letterboxd: return "movieclapper"
        case .imdb: return "star.square"
        case .changeCase: return "textformat"
        case .intelligence: return "pencil.and.scribble"
        case .count: return "number"
        case .shop: return "cart"
        case .amazon: return "shippingbox"
        case .wikipedia: return "building.columns"
        case .goodreads: return "books.vertical"
        case .appleMusic: return "music.note"
        case .addEvent: return "calendar.badge.plus"
        case .addContact: return "person.crop.circle.badge.plus"
        case .addTasks: return "checklist"
        case .replies: return "arrowshape.turn.up.left.2"
        }
    }

    /// IMDb has no fitting SF Symbol: it is drawn as its short name in Plex, so it never reads as a generic glyph.
    var wordmark: String? { self == .imdb ? "IMDb" : nil }

    /// One line for Settings and VoiceOver.
    var detail: String {
        switch self {
        case .openURL: return "Opens a web link without its tracking parameters."
        case .email: return "Starts an email to an address. Nothing is sent."
        case .call: return "Calls with FaceTime or your iPhone."
        case .maps: return "Shows an address or a place in Apple Maps."
        case .calculate: return "Works out a sum, like 12 * (3 + 4)."
        case .convert: return "Turns 5 miles, 72 °F or 3pm PST into yours."
        case .copy: return "Copies the selection."
        case .search: return "Searches the web with your search engine."
        case .translate: return "Translates on this Mac, both ways."
        case .define: return "Looks up one to three words in Dictionary."
        case .pasteClean: return "Pastes what you copied as plain, tidy text."
        case .cleanCopy: return "Copies plain, tidy text with clean links."
        case .letterboxd: return "Searches Letterboxd for a film."
        case .imdb: return "Searches IMDb for a film or series."
        case .changeCase: return "UPPERCASE, lowercase or Title Case."
        case .intelligence: return "Summarize, explain, rewrite, proofread, reply."
        case .count: return "Words, characters and lines."
        case .shop: return "Compares prices for a product."
        case .amazon: return "Searches Amazon for a product."
        case .wikipedia: return "Opens Wikipedia for a person or company."
        case .goodreads: return "Searches Goodreads for a book."
        case .appleMusic: return "Searches Apple Music for a band, album or song."
        case .addEvent: return "Turns a meeting into a calendar entry."
        case .addContact: return "Turns someone’s details into a contact."
        case .addTasks: return "Turns notes with work in them into reminders."
        case .replies: return "Three replies to a message, written ahead."
        }
    }

    /// Whether this action fits the selection. `editable` means the focused field accepts
    /// text; `clipboardHasText` means there is something for Paste Clean to paste; `translates` means
    /// there is a language for the selection to go into; `intelligence` means the on-device model is
    /// ready for the selection's language.
    func isRelevant(_ a: TextAnalysis, editable: Bool, clipboardHasText: Bool, translates: Bool,
                    intelligence: Bool = false, topic: SelectionTopic? = nil, reading: SelectionReading? = nil) -> Bool {
        guard !a.isBlank else { return false }
        let small = a.trimmed.utf16.count <= TextAnalysis.detailLimit
        switch self {
        case .openURL: return a.url != nil
        case .email: return a.email != nil
        case .call: return a.phone != nil
        case .maps: return a.address != nil || topic == .place
        case .calculate: return a.mathResult != nil
        case .convert: return a.conversion != nil
        case .copy: return true
        case .search: return small && a.url == nil && a.email == nil
        case .translate:
            // Without a language (a word or two) the recognizer is not sure, and offering Translate would guess.
            return translates && a.language != nil && a.hasLetters && a.url == nil && a.email == nil
                && a.conversion == nil && a.trimmed.utf16.count <= TextAnalysis.translateLimit
        case .define: return a.isDefinable
        case .pasteClean: return editable && clipboardHasText
        case .cleanCopy: return a.cleanDiffers
        case .letterboxd, .imdb: return topic == .film || a.isDatedTitle
        case .shop, .amazon: return topic == .product
        case .wikipedia: return topic == .person || topic == .company
        case .goodreads: return topic == .book
        case .appleMusic: return topic == .music
        case .addEvent: if case .event = reading { return true } else { return false }
        case .addContact: if case .contact = reading { return true } else { return false }
        case .addTasks: if case .tasks = reading { return true } else { return false }
        case .replies: return reading == .message
        case .changeCase: return a.hasCasedLetters
        case .intelligence: return intelligence && !WritingTask.relevant(for: a, editable: editable).isEmpty
        case .count: return a.wordCount >= 2 || a.characterCount >= 20
        }
    }

    /// Compares base languages, so en-US and en-GB count as the same and zh-Hans and
    /// zh-Hant do not.
    static func sameLanguage(_ a: String, _ b: String) -> Bool { languageKey(a) == languageKey(b) }

    static func languageKey(_ code: String) -> String {
        let parts = code.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
        guard let base = parts.first else { return code.lowercased() }
        if base == "zh" {
            if parts.contains("hant") || parts.contains("tw") || parts.contains("hk") { return "zh-hant" }
            return "zh-hans"
        }
        return String(base)
    }
}

/// Picks the visible actions for one selection, in the user's order.
enum ActionPlanner {
    static func actions(order: [ActionKind], enabled: Set<ActionKind>, analysis: TextAnalysis,
                        editable: Bool, clipboardHasText: Bool, translates: Bool,
                        intelligence: Bool = false, topic: SelectionTopic? = nil,
                        reading: SelectionReading? = nil) -> [ActionKind] {
        order.filter {
            enabled.contains($0) && $0.isRelevant(analysis, editable: editable, clipboardHasText: clipboardHasText,
                                                  translates: translates, intelligence: intelligence, topic: topic, reading: reading)
        }
    }

    /// What the bar shows after reading ahead found more: everything stays where it is, and what is new
    /// comes in at the end, so no button moves under the pointer and no number changes.
    static func extended(_ shown: [ActionKind], with planned: [ActionKind]) -> [ActionKind] {
        shown + planned.filter { !shown.contains($0) }
    }

    /// Completes a stored order with every action it lacks and drops unknown ones. An action that is new
    /// in this version goes after the one it follows by default, not to the end of the user's order.
    static func normalized(_ stored: [String]) -> [ActionKind] {
        var result: [ActionKind] = []
        for kind in stored.compactMap(ActionKind.init(rawValue:)) where !result.contains(kind) { result.append(kind) }
        guard !result.isEmpty else { return ActionKind.defaultOrder }
        for (index, kind) in ActionKind.defaultOrder.enumerated() where !result.contains(kind) {
            let before = index > 0 ? result.firstIndex(of: ActionKind.defaultOrder[index - 1]) : nil
            result.insert(kind, at: before.map { $0 + 1 } ?? 0)
        }
        return result
    }
}
