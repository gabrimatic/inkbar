import CoreGraphics

/// Where the bar goes. Pure geometry in Cocoa coordinates (origin bottom-left of the
/// primary screen).
enum Placement {
    /// Which side of the selection the bar is on.
    enum Side: Sendable { case above, below }

    struct Screen: Sendable {
        /// The full screen frame.
        var frame: CGRect
        /// The frame minus menu bar and Dock.
        var visibleFrame: CGRect
        /// Height of the area at the top that the camera housing covers (0 without a notch).
        var safeTop: CGFloat
    }

    /// The selection the bar points at: its rect, and the x the user's attention is at, which is where
    /// the pointer let go.
    struct Anchor: Sendable, Equatable {
        var rect: CGRect
        var focus: CGFloat
    }

    static let gap: CGFloat = 8
    static let margin: CGFloat = 6

    /// Turns an Accessibility rect (origin top-left of the primary screen, y down) into Cocoa.
    static func cocoaRect(fromAX r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    /// The usable part of a screen: never under the menu bar, the Dock or the notch.
    static func usable(_ s: Screen) -> CGRect {
        var area = s.visibleFrame
        let notchFloor = s.frame.maxY - s.safeTop
        if area.maxY > notchFloor { area.size.height = max(0, notchFloor - area.minY) }
        return area.insetBy(dx: margin, dy: margin)
    }

    /// The screen that shows the anchor: the one containing its centre, else the closest.
    static func screen(for anchor: CGRect, in screens: [Screen]) -> Screen? {
        let mid = CGPoint(x: anchor.midX, y: anchor.midY)
        if let hit = screens.first(where: { $0.frame.contains(mid) }) { return hit }
        return screens.min { distance($0.frame, mid) < distance($1.frame, mid) }
    }

    private static func distance(_ r: CGRect, _ p: CGPoint) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return dx * dx + dy * dy
    }

    /// A centre for something `width` wide that keeps it inside the area.
    static func centre(_ wanted: CGFloat, width: CGFloat, in area: CGRect) -> CGFloat {
        min(max(wanted, area.minX + width / 2), max(area.minX + width / 2, area.maxX - width / 2))
    }

    /// The centre of the bar. Over a selection narrower than the bar it is the selection's centre. Over
    /// a wider one the bar stays over the selection, as close to the pointer as it can.
    static func centre(of size: CGFloat, over anchor: Anchor) -> CGFloat {
        let r = anchor.rect
        guard r.width > size else { return r.midX }
        return min(max(anchor.focus, r.minX + size / 2), r.maxX - size / 2)
    }
}

/// Everything the panel needs to place one bar. The panel is larger than what it shows and does not
/// move while the bar is up: clear parts of it let every click through, and the bar, its note and its
/// cards grow inside it from the edge that faces the selection, so nothing on screen ever jumps.
struct Stage: Equatable {
    let anchor: Placement.Anchor
    let area: CGRect
    /// The panel's frame.
    let panel: CGRect
    var side: Placement.Side
    /// The bar's row of buttons.
    var row: CGRect

    /// How far the panel reaches around the selection, more than any card.
    private static let reach = CGSize(width: 520, height: 520)

    /// `keeping` is the stage of the bar that is up: its panel stays where it is when the new bar fits in it,
    /// so the bar glides from one selection to the next.
    init(anchor: Placement.Anchor, rowWidth: CGFloat, screens: [Placement.Screen], keeping old: Stage? = nil) {
        let rect = anchor.rect
        let screen = Placement.screen(for: rect, in: screens)
        let area = screen.map(Placement.usable) ?? rect.insetBy(dx: -Self.reach.width, dy: -Self.reach.height)
        let height = BarMetrics.height
        self.anchor = anchor
        self.area = area
        let above = rect.maxY + Placement.gap, below = rect.minY - Placement.gap - height
        var y: CGFloat
        if above + height <= area.maxY {
            side = .above
            y = above
        } else if below >= area.minY {
            side = .below
            y = below
        } else {
            // The selection fills the screen's height: sit inside it, near the top, and grow down.
            side = .below
            y = area.maxY - height
        }
        y = min(max(y, area.minY), max(area.minY, area.maxY - height))
        let x = Placement.centre(Placement.centre(of: rowWidth, over: anchor), width: rowWidth, in: area)
        row = CGRect(x: x - rowWidth / 2, y: y, width: rowWidth, height: height)
        // The clear room around the glass is for its shadow.
        let bounds = area.insetBy(dx: -BarMetrics.margin, dy: -BarMetrics.margin)
        let wanted = rect.union(row).insetBy(dx: -Self.reach.width, dy: -Self.reach.height).intersection(bounds)
        if let old, old.area == area, old.panel.contains(row.insetBy(dx: -BarMetrics.margin, dy: -BarMetrics.margin)) {
            panel = old.panel
        } else {
            panel = (wanted.isNull ? row.insetBy(dx: -BarMetrics.margin, dy: -BarMetrics.margin) : wanted).integral
        }
    }

    /// More buttons came: the row grows to the right, and only moves when it would leave the screen.
    mutating func growRow(to width: CGFloat) {
        row.size.width = width
        if row.maxX > area.maxX { row.origin.x = max(area.minX, area.maxX - width) }
    }

    /// Clear height on a side, from the edge the bar sits on to the end of the usable screen.
    func room(_ side: Placement.Side) -> CGFloat {
        side == .above ? area.maxY - edge(.above) : edge(.below) - area.minY
    }

    /// The edge that faces the selection: a surface's bottom above it, its top below it.
    func edge(_ side: Placement.Side) -> CGFloat {
        if side == self.side { return side == .above ? row.minY : row.maxY }
        return side == .above ? anchor.rect.maxY + Placement.gap : anchor.rect.minY - Placement.gap
    }

    /// The side a card of about this height opens on: the bar's own, unless only the other has the room.
    func cardSide(height: CGFloat) -> Placement.Side {
        let other: Placement.Side = side == .above ? .below : .above
        return room(side) < height && room(other) > room(side) ? other : side
    }

    // MARK: Inside the panel, y down

    func x(_ screenX: CGFloat) -> CGFloat { screenX - panel.minX }
    func y(_ screenY: CGFloat) -> CGFloat { panel.maxY - screenY }
}
