import SwiftMath
import SwiftUI
import UIKit

func mathUIColor(onBubble: Bool, dark: Bool) -> UIColor {
    let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
    let color = UIColor(named: onBubble ? "OnBubble" : "Ink") ?? (onBubble ? .white : .label)
    return color.resolvedColor(with: traits)
}

func canRenderMath(_ tex: String) -> Bool {
    let trimmed = tex.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    var error: NSError?
    return MTMathListBuilder.build(fromString: trimmed, error: &error) != nil && error == nil
}

@MainActor
enum MathImageCache {
    typealias Rendered = (image: UIImage, descent: CGFloat)
    private struct Entry {
        var rendered: Rendered?
        var used: Int
    }
    private static var entries: [String: Entry] = [:]
    private static var clock = 0

    static func render(_ tex: String, fontSize: CGFloat, dark: Bool, onBubble: Bool) -> Rendered? {
        let key = "\(tex)\u{1F}\(Int((fontSize * 10).rounded()))\u{1F}\(dark ? 1 : 0)\u{1F}\(onBubble ? 1 : 0)"
        clock += 1
        if let hit = entries[key] {
            entries[key]?.used = clock
            return hit.rendered
        }
        let color = mathUIColor(onBubble: onBubble, dark: dark)
        var builder = MathImage(latex: tex, fontSize: fontSize, textColor: color, labelMode: .text, textAlignment: .left)
        let (error, image, info) = builder.asImage()
        let rendered: Rendered?
        if error == nil, let image, image.size.width > 0, image.size.height > 0 {
            rendered = (image, info?.descent ?? 0)
        } else {
            rendered = nil
        }
        if entries.count >= 128, let oldest = entries.min(by: { $0.value.used < $1.value.used }) {
            entries.removeValue(forKey: oldest.key)
        }
        entries[key] = Entry(rendered: rendered, used: clock)
        return rendered
    }
}

struct BlockMathView: View {
    let tex: String
    let raw: String
    let onBubble: Bool
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 18

    var body: some View {
        if canRenderMath(tex) {
            let color = mathUIColor(onBubble: onBubble, dark: scheme == .dark)
            let label = MathLabelRepresentable(tex: tex, fontSize: fontSize, textColor: color)
            ViewThatFits(in: .horizontal) {
                label.frame(maxWidth: .infinity, alignment: .center)
                ScrollView(.horizontal, showsIndicators: false) { label.padding(.horizontal, 4) }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: raw))
        } else {
            Text(verbatim: raw).codeFont()
                .foregroundStyle(onBubble ? Palette.onBubble : Palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MathLabelRepresentable: UIViewRepresentable {
    let tex: String
    let fontSize: CGFloat
    let textColor: UIColor

    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.displayErrorInline = false
        label.labelMode = .display
        label.textAlignment = .center
        label.backgroundColor = .clear
        label.isOpaque = false
        return label
    }

    func updateUIView(_ label: MTMathUILabel, context: Context) {
        label.fontSize = fontSize
        label.textColor = textColor
        label.latex = tex
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MTMathUILabel, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}
