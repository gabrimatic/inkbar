import SwiftUI

/// Inkbar drawn in the three colours: the pointer drags over a line, the bar comes up over it, Translate
/// opens into a card, and Replace puts the translation in the line's place.
struct BarScene: View {
    var body: some View {
        LoopScene(duration: 9, still: 3.35) { context, size, clock in Self.draw(&context, size, clock) }
    }

    private static let before = "Guten Morgen! Wie geht es dir?"
    private static let after = "Good morning! How are you?"
    private static let symbols = ["doc.on.doc", "magnifyingglass", "character.bubble", "pencil.and.scribble", "textformat"]

    private static func draw(_ context: inout GraphicsContext, _ size: CGSize, _ clock: SceneClock) {
        let page = CGRect(x: size.width / 2 - 196, y: 0, width: 392, height: size.height)
        let line = size.height - 42
        let replaced = clock.ramp(5.95, 6.2) * (1 - clock.ramp(8.3, 8.7))

        // The page: lines of other text around the one that gets selected.
        for (y, share) in [(line - 104, 0.86), (line - 78, 0.62), (line - 52, 0.94), (line - 26, 0.38), (line + 26, 0.74)] {
            context.fill(CGRect(x: page.minX, y: y - 3, width: page.width * share, height: 6), radius: 3, clock.tone(0.14))
        }
        let german = context.resolve(Text(before).font(Look.font(15)).foregroundStyle(clock.text))
        let english = context.resolve(Text(after).font(Look.font(15)).foregroundStyle(clock.text))
        let width = german.measure(in: size).width, newWidth = english.measure(in: size).width

        // The selection grows with the pointer and goes with the next click.
        let start = CGPoint(x: page.minX - 1, y: line), end = CGPoint(x: page.minX + width + 1, y: line)
        let drag = clock.ramp(1.0, 1.9), gone = clock.ramp(7.0, 7.25)
        if drag > 0, gone < 1 {
            let full = width + (newWidth - width) * replaced
            context.fill(CGRect(x: page.minX - 3, y: line - 12, width: (full + 6) * drag, height: 24), radius: 4, Look.accent.opacity(0.55 * (1 - gone)))
        }
        var text = context
        text.opacity = 1 - replaced
        text.draw(german, at: CGPoint(x: page.minX, y: line), anchor: .leading)
        text.opacity = replaced
        text.draw(english, at: CGPoint(x: page.minX, y: line), anchor: .leading)

        // The bar, and the card it turns into.
        let button: CGFloat = 30, inset: CGFloat = 4, count = symbols.count
        let row = CGSize(width: CGFloat(count) * button + 2 * inset, height: 36)
        let card = CGSize(width: 236, height: 92)
        let bottom = line - 19, middle = page.minX + width - row.width / 2 + 4
        let open = clock.ramp(3.6, 3.92), rise = clock.spring(2.15, 0.45), out = clock.ramp(5.85, 6.0)
        let shape = CGSize(width: row.width + (card.width - row.width) * open, height: row.height + (card.height - row.height) * open)
        let surface = CGRect(x: middle - shape.width / 2, y: bottom - shape.height, width: shape.width, height: shape.height)
        let onTranslate = clock.ramp(2.75, 3.2), onReplace = clock.ramp(5.05, 5.5)
        let translate = CGPoint(x: middle - row.width / 2 + inset + 2.5 * button, y: bottom - row.height / 2)
        let replace = CGRect(x: middle + card.width / 2 - 12 - 62, y: bottom - 12 - 22, width: 62, height: 22)
        if rise > 0.01, out < 1 {
            var layer = context
            layer.opacity = Double(min(rise, 1) * (1 - out))
            let scale = 0.86 + 0.14 * rise
            layer.translateBy(x: middle, y: bottom)
            layer.scaleBy(x: scale, y: scale)
            layer.translateBy(x: -middle, y: -bottom)
            layer.fill(surface, radius: 18, clock.ground)
            layer.fill(surface, radius: 18, clock.tone(0.1))
            layer.line(surface, radius: 18, clock.tone(0.26))

            var buttons = layer
            buttons.opacity *= Double(1 - min(open * 2.4, 1))
            for (index, name) in symbols.enumerated() {
                let centre = CGPoint(x: middle - row.width / 2 + inset + (CGFloat(index) + 0.5) * button, y: bottom - row.height / 2)
                if index == 2 {
                    buttons.fill(CGRect(x: centre.x - 14, y: centre.y - 14, width: 28, height: 28), radius: 14, Look.accent.opacity(0.9 * onTranslate))
                }
                buttons.draw(Text(Image(systemName: name)).font(.system(size: 13)).foregroundStyle(index == 2 && onTranslate > 0.5 ? Look.onAccent : clock.text), at: centre)
            }

            var content = layer
            content.opacity *= Double(clock.ramp(3.8, 4.1))
            let left = middle - card.width / 2 + 14, top = bottom - card.height
            content.draw(Text("German → English").font(Look.font(11)).foregroundStyle(clock.tone(0.65)), at: CGPoint(x: left, y: top + 17), anchor: .leading)
            content.draw(Text(after).font(Look.font(13)).foregroundStyle(clock.text), at: CGPoint(x: left, y: top + 38), anchor: .leading)
            let copy = CGRect(x: replace.minX - 52, y: replace.minY, width: 46, height: 22)
            content.fill(copy, radius: 11, clock.tone(0.12))
            content.draw(Text("Copy").font(Look.font(11, .medium)).foregroundStyle(clock.text), at: CGPoint(x: copy.midX, y: copy.midY))
            content.fill(replace, radius: 11, Look.accent)
            content.draw(Text("Replace").font(Look.font(11, .medium)).foregroundStyle(Look.onAccent), at: CGPoint(x: replace.midX, y: replace.midY))
        }

        // The pointer does all of it.
        let rest = CGPoint(x: page.maxX - 24, y: size.height * 0.3)
        var at = mix(rest, start, clock.ramp(0.2, 0.9))
        at = mix(at, end, drag)
        at = mix(at, CGPoint(x: translate.x - 2, y: translate.y), onTranslate)
        at = mix(at, CGPoint(x: replace.midX - 2, y: replace.midY), onReplace)
        at = mix(at, rest, clock.ramp(6.9, 7.7))
        let press = clock.pulse(3.42, 3.66, fade: 0.1) + clock.pulse(5.7, 5.94, fade: 0.1)
        context.pointer(at: at, scale: 1 - 0.12 * press, clock: clock)
    }

    private static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}
