import ImageIO
import SwiftUI
import TeleplyModel
import UIKit

/// The bubble's width on this phone, in points: an answer's page is at most 820 wide with 20 points either side
/// (ConversationView). The thumbnail width is picked from this in pixels (§6.3, §7), not from points: a 411 pt phone at
/// 3× draws a bubble over 1,000 px wide, where 640 would be soft.
@MainActor
private func answerBubbleWidth() -> CGFloat {
    let screen = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen
    let width = screen?.bounds.width ?? 430
    return min(max(width - 40, 200), 820)
}

/// A thumb decoded at about the size it is shown at (§7): ImageIO makes the smaller picture while reading, so a
/// 2400 px photo is never held as 2400 px on a phone.
nonisolated func decodeThumbnail(_ data: Data, maxPixel: Int) -> UIImage? {
    guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return decodeThumbnail(source, maxPixel: maxPixel)
}

nonisolated func decodeThumbnail(_ url: URL, maxPixel: Int) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return decodeThumbnail(source, maxPixel: maxPixel)
}

nonisolated private func decodeThumbnail(_ source: CGImageSource, maxPixel: Int) -> UIImage? {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return UIImage(cgImage: image)
}

/// A picture drawn where the answer put it (§6.1): the bubble's width, at most about 360 points high, its place kept by
/// the computer's `w`/`h` (4:3 when it gave none) while the thumb comes. Grey with the file's name until then; a line
/// and 重试 when it cannot be had. A tall picture keeps its whole height: the box narrows instead of cropping its
/// middle. A tap opens that file's page (the picture page comes with stage B).
struct AnswerPicture: View {
    @Environment(HoldStage.self) private var stage: HoldStage?
    let file: FileRef
    var thumb: ((FileRef, Int) async -> Data?)? = nil
    /// A tap opens the answer's pictures at this one (§6.2); nil keeps the file page's own link.
    var openPicture: ((FileRef) -> Bool)? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    private var ratio: CGFloat {
        guard file.width > 0, file.height > 0 else { return 4 / 3 }
        return CGFloat(file.width) / CGFloat(file.height)
    }

    private var width: CGFloat { answerBubbleWidth() }

    private var height: CGFloat { min(width / ratio, 360) }

    private var shownWidth: CGFloat { height * ratio }

    /// 640 or 1280: the bubble's width in pixels (§6.3).
    private var bucket: Int { pictureWidth(Double(width * displayScale)) }

    private var label: String { file.name.isEmpty ? "图片" : file.name }

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            picture
            Spacer(minLength: 0)
        }
        .padding(.top, 4)
        .task(id: "\(file.id)|\(file.version)|\(file.view)|\(bucket)|\(attempt)") { await load() }
    }

    private var picture: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Palette.panel)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                HStack(spacing: 12) {
                    Text("没能加载缩略图")
                        .noteFont()
                        .foregroundStyle(Palette.muted)
                    Button("重试") {
                        guard stage?.tapsAllowed != false else { return }
                        attempt += 1
                    }
                    .noteFont()
                    .foregroundStyle(Palette.accent)
                }
            } else {
                Text(L(label))
                    .noteFont()
                    .foregroundStyle(Palette.muted)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }
        }
        .frame(width: shownWidth, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            guard stage?.tapsAllowed != false else { return }
            if openPicture?(file) == true { return }
            guard let url = URL(string: answerItemLink(file)) else { return }
            openURL(url)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(LF("查看 %@", label)))
    }

    private func load() async {
        image = nil
        failed = false
        guard let thumb else {
            failed = true
            return
        }
        guard let data = await thumb(file, bucket), let decoded = decodeThumbnail(data, maxPixel: bucket) else {
            failed = true
            return
        }
        image = decoded    }
}

/// A relative picture in a Markdown file's reading view (§5.6): fetched through `/api/file/resource` and drawn where the
/// file put it, the reading width and whole, at most about 360 points high. Without bytes it keeps its place grey with
/// the file's name.
struct ResourcePicture: View {
    let source: String
    var loader: ((String) async -> Data?)?
    @State private var image: UIImage?
    @State private var failed = false

    private var name: String {
        source.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? source
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 360)
            } else {
                Text(failed ? L("这张图没能加载") : name)
                    .noteFont()
                    .foregroundStyle(failed ? Palette.danger : Palette.muted)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .task(id: source) {
            guard let loader else { return }
            guard let data = await loader(source), let decoded = decodeThumbnail(data, maxPixel: pictureDecodeEdge) else {
                failed = true
                return
            }
            image = decoded
        }
    }
}

/// The files an answer names, under its words (§6.1): those it did not draw in place, from link, citation, presented
/// or tool, by `id` deduplicated, a line each (12-23: the name whole; two files of a job often differ only in their last
/// words). A picture shows a small thumb, the rest their type's mark; under the name the size, with 已更新 / 已删除 when the
/// computer says so. At most [fileStripMax]; 还有 N 个 opens the message's own file list.
struct AnswerFileStrip: View {
    @Environment(HoldStage.self) private var stage: HoldStage?
    let message: Message
    var thumb: ((FileRef, Int) async -> Data?)? = nil
    /// A picture card opens the answer's pictures at that one (§6.2); other cards still open their file page.
    var openPicture: ((FileRef) -> Bool)? = nil
    /// 还有 N 个: the message's files, in the 对话文件 sheet.
    var showAll: (String) -> Void = { _ in }
    @Environment(\.openURL) private var openURL

    var body: some View {
        let drawn = drawnPictureIDs(message)
        let files = fileStripFiles(message, drawn: drawn)
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(files.prefix(fileStripMax)) { file in
                    FileStripRow(file: file, thumb: thumb, openPicture: openPicture) { open(file) }
                }
                let extra = fileStripExtra(files)
                if extra > 0 {
                    Button("还有 \(extra) 个") {
                        guard stage?.tapsAllowed != false else { return }
                        showAll(message.id)
                    }
                    .noteFont()
                    .foregroundStyle(Palette.accent)
                    .frame(minHeight: 36)
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 10)
        }
    }

    private func open(_ file: FileRef) {
        guard let url = URL(string: answerItemLink(file)) else { return }
        openURL(url)
    }
}

/// One file: a picture's small thumb (§6.3: 320), else its type's mark, and beside it the whole name and the size.
private struct FileStripRow: View {
    @Environment(HoldStage.self) private var stage: HoldStage?
    let file: FileRef
    let thumb: ((FileRef, Int) async -> Data?)?
    var openPicture: ((FileRef) -> Bool)? = nil
    let open: () -> Void
    @State private var image: UIImage?

    private var label: String { file.name.isEmpty ? "文件" : file.name }

    private var line: String {
        switch file.state {
        case "updated": return LF("%@ · 已更新", byteSize(file.size))
        case "missing": return LF("%@ · 已删除", byteSize(file.size))
        default: return byteSize(file.size)
        }
    }

    var body: some View {
        Button {
            guard stage?.tapsAllowed != false else { return }
            if file.picture, openPicture?(file) == true { return }
            open()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    if file.picture, let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        // A file that is not a picture, or a picture with no thumb yet: its type's own mark (§4.2, §4.3).
                        FileTypeIcon(name: file.name, size: 32)
                    }
                }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L(label))
                        .smallBodyFont()
                        .foregroundStyle(Palette.ink)
                        .multilineTextAlignment(.leading)
                    if !line.isEmpty {
                        Text(line)
                            .captionFont()
                            .foregroundStyle(Palette.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 52)
            .background(Palette.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(LF("打开 %@", label)))
        .task(id: "\(file.id)|\(file.version)|\(file.view)") {
            guard file.picture, let thumb, let data = await thumb(file, 320) else { return }
            image = decodeThumbnail(data, maxPixel: 320)
        }
    }
}
