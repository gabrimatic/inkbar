import AppKit
import Carbon

/// Puts text into the field the selection came from: through Accessibility when the
/// app allows it, otherwise as a paste with the clipboard given back afterwards.
@MainActor
enum TextInserter {
    /// Replaces the selection. Returns false when that could not be done safely, with nothing changed.
    static func replace(_ context: SelectionContext, with new: String) async -> Bool {
        guard !IsSecureEventInputEnabled() else { return false }
        if let element = context.element {
            // The app may have moved its selection since. Bring it back, or leave the text alone.
            if AXText.stillSelects(element, context.text) == false {
                guard let range = context.range, AXText.select(element, range), AXText.stillSelects(element, context.text) == true else { return false }
            }
            if AXText.replaceSelection(element, with: new) {
                // Some apps say yes and do nothing.
                guard new != context.text else { return true }
                try? await Task.sleep(for: .milliseconds(120))
                if AXText.stillSelects(element, context.text) != true { return true }
            }
        }
        return await paste(new, into: context.pid)
    }

    /// `new` with the spaces and line breaks the selection had at its ends. A triple-click selects the
    /// line's own break, and replacing without it would pull the next line up.
    static func keepingEdges(of old: String, _ new: String) -> String {
        let blank = CharacterSet.whitespacesAndNewlines
        func isBlank(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy(blank.contains) }
        let trimmed = new.trimmingCharacters(in: blank)
        guard !trimmed.isEmpty, !old.allSatisfy(isBlank) else { return new }
        return String(old.prefix(while: isBlank)) + trimmed + String(old.reversed().prefix(while: isBlank).reversed())
    }

    private static func paste(_ text: String, into pid: pid_t) async -> Bool {
        guard await inFront(pid), !IsSecureEventInputEnabled(), let (loan, turn) = ClipboardLoan.borrow() else { return false }
        let staged = StagedText(text)
        staged.stage()
        loan.wrote()
        guard KeySynth.paste() else {
            loan.giveBack(turn)
            return false
        }
        // The clipboard goes back once the app has read the text: half a second at least, for apps that
        // read it more than once, and three when the app is slow.
        Task { @MainActor in
            for step in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                if step >= 4, staged.wasTaken { break }
            }
            loan.giveBack(turn)
        }
        return true
    }

    /// A paste goes to the app in front, so the selection's own app must be that one.
    private static func inFront(_ pid: pid_t) async -> Bool {
        for step in 0..<20 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
            if step == 0 { AXText.bringForward(pid: pid) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}
