import AppKit
import SwiftUI

/// How much motion and feedback the bar uses right now: less under Reduce Motion, Low
/// Power Mode, or when the Mac is running hot.
@MainActor
enum Effects {
    struct State: Equatable {
        var reduceMotion = false
        var lowPower = false
        var hot = false

        /// Springs run only when nothing asks for less.
        var full: Bool { !reduceMotion && !lowPower && !hot }

        /// The bar comes up.
        var entrance: Animation { full ? .spring(duration: 0.3, bounce: 0.22) : .easeOut(duration: 0.12) }
        /// The bar changes: into a card, into a word of feedback, or with one more button.
        var change: Animation { full ? .spring(duration: 0.3, bounce: 0.1) : .easeOut(duration: 0.12) }
    }

    /// The bar goes: always a short fade, never a cut.
    static let exit = Animation.easeIn(duration: 0.12)
    static let exitTime: Duration = .milliseconds(140)

    static func current() -> State {
        let info = ProcessInfo.processInfo
        return State(reduceMotion: Look.reduceMotion,
                     lowPower: info.isLowPowerModeEnabled,
                     hot: info.thermalState == .serious || info.thermalState == .critical)
    }

    /// A light tap from the Force Touch trackpad. Felt only while a finger rests on it,
    /// which is exactly when the user just selected or clicked.
    static func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern, enabled: Bool) {
        guard enabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Tells VoiceOver users the bar is there and how to use it, without moving their cursor.
    static func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    /// Whether a scroll event moves the page under the bar. Events left over from a fling that began
    /// before the bar appeared carry only a momentum phase, and two fingers resting on the trackpad
    /// send events that move nothing. Neither may close the bar.
    static func scrolls(phase: NSEvent.Phase, momentumPhase: NSEvent.Phase, delta: CGFloat) -> Bool {
        delta != 0 && !(phase.isEmpty && !momentumPhase.isEmpty)
    }
}
