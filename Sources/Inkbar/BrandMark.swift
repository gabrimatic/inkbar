import AppKit

/// Inkbar's mark: selected text with the cursor at its end, and the bar of actions that comes up over it.
enum BrandMark {
    static let share: CGFloat = 0.7

    /// A drop of ink, `height` tall.
    static func drop(_ x: CGFloat, _ top: CGFloat, _ height: CGFloat) -> CGPath {
        let k = height / 17.6
        func at(_ px: CGFloat, _ py: CGFloat) -> CGPoint { CGPoint(x: x + (px - 12) * k, y: top + (py - 1) * k) }
        let path = CGMutablePath()
        path.move(to: at(12, 1))
        path.addCurve(to: at(19.4, 11.6), control1: at(14.2, 4.2), control2: at(19.4, 6.8))
        path.addCurve(to: at(12, 18.6), control1: at(19.4, 15.6), control2: at(16.1, 18.6))
        path.addCurve(to: at(4.6, 11.6), control1: at(7.9, 18.6), control2: at(4.6, 15.6))
        path.addCurve(to: at(12, 1), control1: at(4.6, 6.8), control2: at(9.8, 4.2))
        path.closeSubpath()
        return path
    }

    private static func cursor(weight: CGFloat) -> CGPath {
        Mark.rounded(20.65 - weight / 2, 13.4, weight, 9.8, 0.3)
            .union(Mark.rounded(18.1, 13, 5.1, weight, weight / 2), using: .winding)
            .union(Mark.rounded(18.1, 23.6 - weight, 5.1, weight, weight / 2), using: .winding)
    }

    static let layers = [MarkLayer(name: "text", path: Mark.joined([Mark.rounded(3.2, 16.1, 10.8, 1.7, 0.85), Mark.rounded(3.2, 19.2, 6.8, 1.7, 0.85)])),
                         MarkLayer(name: "cursor", path: cursor(weight: 2)),
                         MarkLayer(name: "selection", path: Mark.rounded(0.8, 13.8, 15.6, 9.4, 2.2), tone: .accent),
                         MarkLayer(name: "bar", path: Mark.rounded(0.8, 0.8, 22.4, 10, 5).cutting(drop(6.4, 2.6, 6.2), Mark.circle(12.8, 5.8, 1.55), Mark.circle(18.2, 5.8, 1.55)))]

    /// The same drawing for 18 points, with the detail that size can carry.
    static let menuLayers = [MarkLayer(name: "cursor", path: cursor(weight: 2)),
                             MarkLayer(name: "selection", path: Mark.rounded(0.6, 14, 15.6, 8.6, 2.2), tone: .accent),
                             MarkLayer(name: "bar", path: Mark.rounded(0.6, 1, 22.8, 10, 5).cutting(drop(6.4, 2.6, 6.6), Mark.circle(12.8, 6, 1.7), Mark.circle(18.4, 6, 1.7)))]

    static func menuBarImage(description: String) -> NSImage { Mark.menuBarImage(menuLayers, description: description) }
}
