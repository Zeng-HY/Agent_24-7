import SwiftUI
import TeleplyModel
import UIKit

/// The sheet of paper in front of a thing (docs/ios-desk/design.md §2.4): what came out of it, so that it is known without
/// reading, and the mark of the assistant that did it on its corner. It draws only what it is given.
struct PaperView: View {
    enum Size {
        /// In a row of the first page: a box of 48 × 56.
        case row
        /// In 全部: 64 × 68.
        case tile
        /// Beside a title: 34 × 40.
        case title
    }

    let face: PaperFace
    /// The thing's name: the colour of a sheet with nothing but a character on it comes from it.
    let name: String
    let app: String
    var size = Size.row
    /// Finished and not looked at yet: a blue dot.
    var fresh = false
    /// Several conversations belong to it: a second sheet looks out behind.
    var stacked = false
    /// The small picture of a picture (AppModel.desk.picture): a conversation's key and the file's number.
    var picture: (String, Int) async -> Data? = { _, _ in nil }

    @Environment(\.colorScheme) private var scheme

    private var measures: PaperMeasures {
        switch size {
        case .row:
            PaperMeasures(box: CGSize(width: 48, height: 56), page: CGSize(width: 42, height: 53.5),
                          wide: CGSize(width: 50, height: 37.5), square: 46, badge: 25, right: 8, down: 4, dot: 12, radius: 4)
        case .tile:
            PaperMeasures(box: CGSize(width: 64, height: 68), page: CGSize(width: 50, height: 63.6),
                          wide: CGSize(width: 60, height: 45), square: 56, badge: 28, right: 9, down: 4, dot: 12, radius: 4)
        case .title:
            PaperMeasures(box: CGSize(width: 34, height: 40), page: CGSize(width: 30, height: 38.2),
                          wide: CGSize(width: 36, height: 27), square: 33, badge: 17, right: 4, down: 2, dot: 10, radius: 3)
        }
    }

    var body: some View {
        let m = measures
        let sheet = m.sheet(for: face)
        artwork
            .frame(width: sheet.width, height: sheet.height)
            .modifier(PaperEdge(radius: m.radius))
            .background {
                if stacked {
                    Color.white
                        .modifier(PaperEdge(radius: m.radius))
                        .rotationEffect(.degrees(4))
                        .offset(x: 4, y: -3)
                }
            }
            .frame(width: m.box.width, height: m.box.height)
            .overlay(alignment: .bottomTrailing) {
                AgentBadge(app: app, size: m.badge).offset(x: m.right, y: m.down)
            }
            .overlay(alignment: .topLeading) {
                if fresh {
                    Circle().fill(Look.fresh)
                        .frame(width: m.dot, height: m.dot)
                        .background(Circle().fill(Look.desk).padding(-2.5))
                        .offset(x: -4, y: -3)
                }
            }
            .brightness(scheme == .dark ? -0.08 : 0)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var artwork: some View {
        switch face {
        case .file(let kind):
            PaperArt(kind: kind)
        case .picture(let key, let n, let at):
            let id = key + "|" + String(n) + "|" + String(at)
            PaperPicture(id: id, key: key, n: n, picture: picture).id(id)
        case .number(let value, let unit):
            PaperNumber(value: value, unit: unit)
        case .letter(let letter):
            let tint = Self.tints[paperTint(name)]
            Look.solid(tint.0).overlay {
                Text(verbatim: letter)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(Look.solid(tint.1))
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
        }
    }

    private static let tints: [(UInt32, UInt32)] = [
        (0xF3E9DC, 0x8A5A2B), (0xE3ECF7, 0x2F5E96), (0xE5F0E4, 0x3C6E3A), (0xF6E3E4, 0x9A4048),
        (0xECE6F6, 0x6147A0), (0xE0F0EF, 0x22706B), (0xF5EFD6, 0x7D6414), (0xE9EAEE, 0x4A5060)
    ]
}

private struct PaperMeasures {
    let box: CGSize
    let page: CGSize
    let wide: CGSize
    let square: CGFloat
    let badge: CGFloat
    let right: CGFloat
    let down: CGFloat
    let dot: CGFloat
    let radius: CGFloat

    func sheet(for face: PaperFace) -> CGSize {
        switch face {
        case .picture: CGSize(width: square, height: square)
        case .file(let kind) where ["ppt", "web", "film"].contains(kind): wide
        default: page
        }
    }
}

private struct PaperEdge: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        let edge = RoundedRectangle(cornerRadius: radius)
        let ink = Look.solid(0x141820)
        content
            .background(.white)
            .clipShape(edge)
            .overlay(edge.stroke(ink.opacity(0.16), lineWidth: 0.5))
            .background {
                edge.fill(Color.white
                    .shadow(.drop(color: ink.opacity(0.10), radius: 2, y: 1))
                    .shadow(.drop(color: ink.opacity(0.11), radius: 12, y: 5)))
            }
    }
}

private struct PaperNumber: View {
    let value: String
    let unit: String

    var body: some View {
        let points: CGFloat = value.count >= 5 ? 14 : value.count == 4 ? 17 : 22
        VStack(spacing: 0) {
            Text(verbatim: value)
                .font(.system(size: points, weight: .bold))
                .tracking(-0.5)
                .foregroundStyle(Look.solid(0x1D1D1F))
            if !unit.isEmpty {
                let unitSize: CGFloat = unit.count > 4 ? 10 * 4 / CGFloat(unit.count) : 10
                Text(verbatim: unit)
                    .font(.system(size: unitSize))
                    .foregroundStyle(Look.solid(0x64676D))
                    .frame(maxWidth: 40)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.25)
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A row can be made again as a tile or a title. Its first frame should already have the decoded image.
@MainActor
private enum PaperPictures {
    private static var order: [String] = []
    private(set) static var images: [String: UIImage] = [:]

    static func keep(_ image: UIImage, for id: String) {
        if images[id] == nil {
            if order.count == 60 { images.removeValue(forKey: order.removeFirst()) }
            order.append(id)
        }
        images[id] = image
    }
}

/// Drawn once into colours of its own, away from the screen, its longer side at most so many pixels. A PNG with a palette cannot be
/// prepared by the system, and handed over as it was it came to the screen with black pieces in it (iOS 26.5, 12-28).
nonisolated func drawnPicture(_ data: Data, upTo side: CGFloat) -> UIImage? {
    guard let source = UIImage(data: data), source.size.width > 0, source.size.height > 0 else { return nil }
    let part = min(1, side / max(source.size.width, source.size.height))
    let size = CGSize(width: (source.size.width * part).rounded(), height: (source.size.height * part).rounded())
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in source.draw(in: CGRect(origin: .zero, size: size)) }
}

private struct PaperPicture: View {
    let id: String
    let key: String
    let n: Int
    let picture: (String, Int) async -> Data?
    @State private var image: UIImage?

    var body: some View {
        Look.solid(0xE9EAEE)
            .overlay {
                if let shown = image ?? PaperPictures.images[id] {
                    Image(uiImage: shown).resizable().scaledToFill().transition(.opacity)
                } else {
                    Image(systemName: "photo").foregroundStyle(Look.solid(0x64676D))
                }
            }
            .clipped()
            .task(id: id) {
                guard image == nil else { return }
                if let cached = PaperPictures.images[id] {
                    image = cached
                    return
                }
                guard let data = await picture(key, n), !Task.isCancelled,
                      let ready = await Task.detached(operation: { drawnPicture(data, upTo: 400) }).value, !Task.isCancelled else { return }
                PaperPictures.keep(ready, for: id)
                withAnimation(.easeOut(duration: 0.2)) { image = ready }
            }
    }
}
