import CoreGraphics
import Foundation
import TeleplyModel

struct Passage {
    let place: String
    let text: String
    let top: CGFloat
    let height: CGFloat
}

/// Heights survive a scroll. Only the finger needs a position, once, in the answer's own coordinates.
final class Passages {
    var blocks: [MarkdownBlock] = []
    var heights: [Int: CGFloat] = [:]
    var parts: [Int: [Int: CGFloat]] = [:]

    func at(_ y: CGFloat) -> Passage? {
        guard y >= -12 else { return nil }
        var top: CGFloat = 0
        for index in blocks.indices {
            guard let height = heights[index] else { return nil }
            let end = top + height
            let last = index == blocks.count - 1
            // A heading's extra padding belongs to the gap. Split the whole gap at its midpoint.
            let reach: CGFloat = last ? 12 : (12 + inset(index + 1)) / 2
            if y <= end + reach {
                let block = blocks[index]
                switch block {
                case .list(_, _, let items):
                    return part(at: y, in: index, top: top, count: items.count, gap: 6) { lines(items[$0]) }
                case .table(let header, let rows):
                    return part(at: y, in: index, top: top, count: rows.count + 1, gap: 0) {
                        cells($0 == 0 ? header : rows[$0 - 1])
                    }
                default:
                    let skip = inset(index)
                    return passage(String(index), plainText(block), top + skip, height - skip)
                }
            }
            top = end + 12
        }
        return nil
    }

    private func inset(_ index: Int) -> CGFloat {
        if index > 0, case .heading = blocks[index] { return 8 }
        return 0
    }

    private func part(at y: CGFloat, in index: Int, top: CGFloat, count: Int, gap: CGFloat,
                      text: (Int) -> String) -> Passage? {
        var start = top
        for n in 0..<count {
            guard let height = parts[index]?[n] else { return nil }
            if y <= start + height + gap / 2 || n == count - 1 {
                return passage("\(index).\(n)", text(n), start, height)
            }
            start += height + gap
        }
        return nil
    }

    private func passage(_ place: String, _ text: String, _ top: CGFloat, _ height: CGFloat) -> Passage? {
        guard height > 0, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Passage(place: place, text: text, top: top, height: height)
    }
}

private func lines(_ blocks: [MarkdownBlock]) -> String {
    blocks.map { plainText($0) }.filter { !$0.isEmpty }.joined(separator: "\n")
}

private func cells(_ values: [String]) -> String {
    guard values.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return "" }
    return values.joined(separator: " · ")
}

func plainText(_ block: MarkdownBlock) -> String {
    switch block {
    case .heading(_, let runs), .paragraph(let runs): return runs.plain
    case .code(_, let raw), .math(_, let raw), .html(let raw): return raw
    case .pictureParagraph(let pieces):
        return pieces.compactMap { piece -> String? in
            if case .words(let runs) = piece { return runs.plain }
            return nil
        }.joined(separator: "\n")
    case .quote(let children), .callout(_, let children): return lines(children)
    case .list(_, _, let items): return items.map { lines($0) }.joined(separator: "\n")
    case .table(let header, let rows): return ([header] + rows).map { cells($0) }.joined(separator: "\n")
    case .rule: return ""
    }
}
