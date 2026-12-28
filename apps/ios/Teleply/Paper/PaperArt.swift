import SwiftUI

/// A single coordinate system keeps the strokes in the same proportions on a card and beside a title.
struct PaperArt: View {
    let kind: String

    var body: some View {
        let wide = ["ppt", "web", "film"].contains(kind)
        Canvas { context, size in
            context.scaleBy(x: size.width / (wide ? 56 : 44), y: size.height / (wide ? 42 : 56))
            switch kind {
            case "word": context.word()
            case "excel": context.excel()
            case "ppt": context.slides()
            case "web": context.web()
            case "pdf": context.pdf()
            case "text": context.lines()
            case "code": context.code()
            case "pack": context.pack()
            case "film": context.film()
            case "sound": context.sound()
            default: context.document()
            }
        }
        .background(.white)
        .accessibilityHidden(true)
    }
}

private extension GraphicsContext {
    nonisolated func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ rgb: UInt32, radius: CGFloat = 0) {
        let rect = CGRect(x: x, y: y, width: width, height: height)
        let path = Path(roundedRect: rect, cornerRadius: radius, style: .circular)
        fill(path, with: .color(Look.solid(rgb)))
    }

    nonisolated func line(_ y: CGFloat, _ width: CGFloat, _ rgb: UInt32 = 0xC5C8CF, x: CGFloat = 8) {
        block(x, y, width, 2.3, rgb, radius: 1.15)
    }

    nonisolated func word() {
        line(8, 20, 0x33353B, x: 12)
        let widths: [CGFloat] = [28, 24, 28, 20, 27, 28, 16]
        for (index, width) in widths.enumerated() {
            line(15 + CGFloat(index) * 5, width)
        }
    }

    nonisolated func excel() {
        block(5, 7, 34, 7, 0x1F7A46)
        for row in 0..<5 {
            let y = 14 + CGFloat(row) * 7
            let ink: UInt32 = row == 0 ? 0x3B3D44 : 0xB9BEC6
            var rule = Path()
            rule.move(to: CGPoint(x: 5, y: y + 7))
            rule.addLine(to: CGPoint(x: 39, y: y + 7))
            stroke(rule, with: .color(Look.solid(0xD5DBD7)), lineWidth: 1)
            line(y + 2.5, 8, ink, x: 7.5)
            line(y + 2.5, 6, ink, x: 19.5)
            line(y + 2.5, 6, ink, x: 30.5)
        }
        var columns = Path()
        for x in [CGFloat(17), 28] {
            columns.move(to: CGPoint(x: x, y: 7))
            columns.addLine(to: CGPoint(x: x, y: 49))
        }
        stroke(columns, with: .color(Look.solid(0xD5DBD7)), lineWidth: 1)
    }

    nonisolated func slides() {
        line(6, 22, 0x33353B, x: 6)
        block(8, 25, 8, 12, 0xA9C4EF, radius: 1)
        block(18, 20, 8, 17, 0x7EA8EA, radius: 1)
        block(28, 23, 8, 14, 0xA9C4EF, radius: 1)
        block(38, 15, 8, 22, 0x2C6BD3, radius: 1)
    }

    nonisolated func web() {
        block(0, 0, 56, 6, 0xE6E8EC)
        block(2.8, 1.8, 2.4, 2.4, 0xF0695F, radius: 1.2)
        block(6.8, 1.8, 2.4, 2.4, 0xF3B94D, radius: 1.2)
        block(5, 10, 46, 15, 0x6957D8, radius: 2)
        line(14, 18, 0xFFFFFF, x: 9)
        line(18.5, 12, 0xC9C1F5, x: 9)
        for x in [CGFloat(5), 21, 37] {
            block(x, 29, 14, 9, 0xECEAF9, radius: 1.5)
        }
    }

    nonisolated func pdf() {
        var fold = Path()
        fold.move(to: CGPoint(x: 31, y: 0))
        fold.addLine(to: CGPoint(x: 44, y: 13))
        fold.addLine(to: CGPoint(x: 31, y: 13))
        fold.closeSubpath()
        fill(fold, with: .color(Look.solid(0xC5C8CF)))
        let label = Text(verbatim: "PDF").font(.system(size: 14, weight: .bold)).foregroundStyle(Look.solid(0xC33B38))
        draw(label, at: CGPoint(x: 22, y: 28))
    }

    nonisolated func lines() {
        line(16, 28)
        line(23, 22)
        line(30, 26)
        line(37, 15)
    }

    nonisolated func code() {
        block(0, 0, 44, 56, 0x23262E)
        line(11, 23, 0xBCA9F8)
        line(18, 21, 0x7EA8EA, x: 13)
        line(25, 17, 0x92D3AF, x: 18)
        line(32, 13, 0xF2C27C, x: 13)
        line(39, 9, 0xBCA9F8)
    }

    nonisolated func pack() {
        block(21, 0, 2, 33, 0xC5C8CF)
        for tooth in 0..<10 {
            block(tooth.isMultiple(of: 2) ? 18 : 22, CGFloat(tooth) * 3, 4, 2.3, 0x838995)
        }
        block(17, 30, 10, 13, 0x64676D, radius: 2)
        block(20, 36, 4, 4, 0xFFFFFF, radius: 1)
    }

    nonisolated func film() {
        block(0, 0, 56, 42, 0x23262E)
        var play = Path()
        play.move(to: CGPoint(x: 22, y: 12))
        play.addLine(to: CGPoint(x: 37, y: 21))
        play.addLine(to: CGPoint(x: 22, y: 30))
        play.closeSubpath()
        fill(play, with: .color(.white))
    }

    nonisolated func sound() {
        let heights: [CGFloat] = [6, 13, 23, 15, 32, 19, 10, 17, 6]
        for (index, height) in heights.enumerated() {
            block(4.85 + CGFloat(index) * 4, 28 - height / 2, 2.3, height, 0x64676D, radius: 1.15)
        }
    }

    nonisolated func document() {
        let symbol = Text(Image(systemName: "doc")).font(.system(size: 21)).foregroundStyle(Look.solid(0x64676D))
        draw(symbol, at: CGPoint(x: 22, y: 28))
    }
}
