import SwiftUI

/// All rectangles stay in window coordinates until they are drawn. The extra reach of a slot never moves with its mark.
struct HoldPlan {
    let start: CGPoint
    let strip: CGRect
    let slots: [CGRect]
    let above: Bool
    let card: CGRect

    init(frame: CGRect, start: CGPoint, window: CGRect, safe: CGRect, count: Int) {
        self.start = start
        let bounds = safe.intersection(window)
        let area = bounds.isNull ? window : bounds
        let width = min(344, max(0, area.width - 24))
        let top = frame.minY - area.minY
        let bottom = area.maxY - frame.maxY
        let minimum: CGFloat = 120 + 10 + 64 + 12
        let up: Bool
        let y: CGFloat
        var gap: CGFloat = 10
        if top > 232 || (bottom < minimum && top >= minimum) {
            up = true
            y = frame.minY - 12 - 64
        } else if bottom >= minimum {
            up = false
            y = frame.maxY + 12
        } else {
            // A passage can fill the screen. Keep the strip near the finger and leave the card room to grow away.
            let before = start.y - area.minY
            let after = area.maxY - start.y
            if before >= minimum {
                up = true
                y = max(area.minY + 130, start.y - 96)
            } else if after >= minimum {
                up = false
                y = min(area.maxY - 194, start.y + 32)
            } else {
                // In a short landscape window the finger needs the gap itself.
                up = after < 132
                y = up ? min(area.maxY - 64, start.y + 32) : max(area.minY, start.y - 96)
                gap = up ? y - start.y + 12 : start.y + 12 - (y + 64)
            }
        }

        let bar = CGRect(x: area.midX - width / 2, y: y, width: width, height: 64)
        strip = bar
        let step = max(0, width - 16) / CGFloat(max(count, 1))
        slots = (0..<count).map { index in
            CGRect(x: bar.minX + 8 + CGFloat(index) * step, y: bar.minY, width: step, height: bar.height)
        }
        above = up
        let first = up ? area.minY : bar.maxY + gap
        let last = up ? bar.minY - gap : area.maxY
        card = CGRect(x: area.minX + Look.side, y: first, width: max(0, area.width - 2 * Look.side), height: max(0, last - first))
    }

    /// The finger's own side of the strip counts for nothing. Beyond it what was chosen stays chosen, for a thumb that goes too far;
    /// the way back to where it lay takes the choice back.
    func slot(at point: CGPoint) -> Int? {
        let there = strip.midY < start.y ? point.y <= strip.maxY : point.y >= strip.minY
        guard there, point.x > strip.minX - 40, point.x < strip.maxX + 40, !slots.isEmpty else { return nil }
        return slots.firstIndex { point.x < $0.maxX } ?? (slots.count - 1)
    }
}
