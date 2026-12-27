import SwiftUI
import TeleplyModel
import UIKit

/// A file a turn made, small, under its row on the first page: its kind and its name (docs/ios-desk/design.md §3.5).
struct MadeChip: View {
    let file: DeskMade
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .resizable().scaledToFit()
                    .frame(width: 18, height: 18)
                    .foregroundStyle(ink)
                    .accessibilityHidden(true)
                AtMost(limit: 180) {
                    Text(verbatim: file.name)
                        .scaledFont(14, relativeTo: .subheadline)
                        .foregroundStyle(Look.ink)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(Look.float, in: RoundedRectangle(cornerRadius: 12))
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .padding(.vertical, -5)
    }

    private var symbol: String {
        switch file.kind {
        case "word": "doc.text"
        case "excel": "tablecells"
        case "ppt": "chart.bar.doc.horizontal"
        case "pdf": "doc.richtext"
        case "picture": "photo"
        case "film": "film"
        case "sound": "waveform"
        case "web": "globe"
        case "code": "chevron.left.forwardslash.chevron.right"
        case "pack": "doc.zipper"
        default: "doc"
        }
    }

    private var ink: Color {
        switch file.kind {
        case "excel": Look.solid(0x1F7A46)
        case "ppt": Look.solid(0x2C6BD3)
        case "pdf": Look.solid(0xC33B38)
        default: Look.dim
        }
    }
}

/// Its one view as wide as it wants to be, at most [limit]. A frame(maxWidth:) would take all of that for a short name too.
private nonisolated struct AtMost: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: min(proposal.width ?? limit, limit), height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// The same as a card of its own at the end of the conversation (design.md §7.4).
struct MadeCard: View {
    let file: DeskMade
    var picture: () async -> Data? = { nil }
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Group {
                if file.kind == "picture" {
                    VStack(alignment: .leading, spacing: 8) {
                        MadePicture(picture: picture).id(file.id)
                        caption
                    }
                } else {
                    HStack(spacing: 12) {
                        preview
                        caption
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
    }

    private var caption: some View {
        let name = file.rest ? LF("另外 %lld 个在 %@", Int64(file.count), file.name) : file.name
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name)
                    .scaledFont(16)
                    .foregroundStyle(Look.ink)
                    .lineLimit(file.kind == "picture" ? 1 : 2)
                    .truncationMode(.middle)
                if file.kind == "web" {
                    Text("网页")
                } else if !file.rest && file.kind != "picture" && file.size > 0 {
                    Text(verbatim: byteSize(file.size))
                }
            }
            .scaledFont(13, relativeTo: .footnote)
            .foregroundStyle(Palette.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right")
                .scaledFont(13, relativeTo: .footnote)
                .foregroundStyle(Palette.muted)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var preview: some View {
        if file.rest {
            Image(systemName: "folder")
                .scaledFont(28)
                .foregroundStyle(Look.dim)
                .frame(width: 46, height: 58)
                .accessibilityHidden(true)
        } else {
            MadePaper(kind: file.kind)
        }
    }
}

private struct MadePaper: View {
    let kind: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let wide = ["ppt", "web", "film"].contains(kind)
        let edge = RoundedRectangle(cornerRadius: 4)
        PaperArt(kind: kind)
            .frame(width: 46, height: wide ? 34.5 : 58)
            .frame(width: 46, height: 58)
            .background(.white)
            .clipShape(edge)
            .overlay(edge.stroke(Look.solid(0x141820).opacity(0.16), lineWidth: 0.5))
            .brightness(scheme == .dark ? -0.08 : 0)
    }
}

private struct MadePicture: View {
    let picture: () async -> Data?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Color.clear
                    .aspectRatio(image.size.width / image.size.height, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 220)
                    .overlay { Image(uiImage: image).resizable().scaledToFill() }
            } else {
                Look.track.frame(height: 160)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityHidden(true)
        .task {
            guard image == nil, let data = await picture(), !Task.isCancelled, let source = UIImage(data: data) else { return }
            // Not every picture can be decoded ahead (a PNG with a palette).
            let ready = await source.byPreparingForDisplay() ?? source
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) { image = ready }
        }
    }
}
