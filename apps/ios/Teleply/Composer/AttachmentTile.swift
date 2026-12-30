import SwiftUI
import UIKit

/// One attachment or reference in the message's box: what it is, its name, how far it has gone up, and ✕.
struct AttachmentTile: View {
    let symbol: String
    let name: String
    let status: String?
    let failed: Bool
    let removeLabel: String
    /// A file's own name, when its type's mark is drawn instead of [symbol] (§4.2).
    var markName: String? = nil
    /// A picture's preview: shown in place of its icon and name, opened large when tapped where [look] can do that.
    var preview: URL?
    var look: ((URL) -> Void)?
    let remove: () -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 6) {
            if let preview, let thumbnail {
                let picture = Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Group {
                    if let look {
                        Button { look(preview) } label: { picture }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text(LF("放大看 %@", name)))
                    } else {
                        picture.accessibilityHidden(true)
                    }
                }
                .padding(.vertical, 4)
            } else if let markName {
                FileTypeIcon(name: markName, size: 24)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(failed ? Palette.danger : Palette.muted)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 0) {
                if thumbnail == nil {
                    // The whole name: two files of a job often differ only in their last words.
                    Text(name)
                        .captionFont()
                        .foregroundStyle(Palette.ink)
                }
                if let status {
                    Text(L(status))
                        .scaledFont(11, relativeTo: .caption2)
                        .foregroundStyle(failed ? Palette.danger : Palette.muted)
                        .lineLimit(1)
                }
            }
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(removeLabel))
        }
        .padding(.leading, thumbnail == nil ? 10 : 4)
        .frame(maxWidth: 200, alignment: .leading)
        .background(failed ? Palette.stopFill : Palette.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(status.map { LF("%@，%@", name, L($0)) } ?? name))
        // Drawn small from the preview, away from the screen. Another one takes the place of the last only once it is drawn.
        .task(id: preview) {
            guard let preview else {
                thumbnail = nil
                return
            }
            let image = await UIImage(contentsOfFile: preview.path)?.byPreparingThumbnail(ofSize: CGSize(width: 120, height: 120))
            if !Task.isCancelled { thumbnail = image }
        }
    }
}
