import SwiftUI
import TeleplyModel

/// A source's own mark (spec 2.4, 4.2): Codex's cloud in ink, Claude's orange and DeepSeek's blue, from the
/// vector assets made out of Android Brand.kt. Any other assistant draws the generic mark — one SF Symbol — as the
/// website's generic icon does; a remote icon is not downloaded yet (handoff 3.3).
struct SourceMark: View {
    let app: String
    var size: CGFloat = 18
    /// Another colour than its own: Look.markOnBlack on black, Look.markOnWhite on a paper's corner.
    var color: Color?

    var body: some View {
        Group {
            if app == "antigravity" {
                // Same monochrome contour as the Android picker and directory.
                Canvas { context, size in
                    context.scaleBy(x: size.width / 360, y: size.height / 360)
                    var p = Path()
                    p.move(to: CGPoint(x: 180, y: 38))
                    p.addCurve(to: CGPoint(x: 35, y: 295), control1: CGPoint(x: 100, y: 38), control2: CGPoint(x: 104, y: 220))
                    p.addCurve(to: CGPoint(x: 61, y: 314), control1: CGPoint(x: 10, y: 321), control2: CGPoint(x: 40, y: 331))
                    p.addCurve(to: CGPoint(x: 180, y: 190), control1: CGPoint(x: 124, y: 269), control2: CGPoint(x: 114, y: 190))
                    p.addCurve(to: CGPoint(x: 299, y: 314), control1: CGPoint(x: 246, y: 190), control2: CGPoint(x: 236, y: 269))
                    p.addCurve(to: CGPoint(x: 325, y: 295), control1: CGPoint(x: 320, y: 331), control2: CGPoint(x: 350, y: 321))
                    p.addCurve(to: CGPoint(x: 180, y: 38), control1: CGPoint(x: 256, y: 220), control2: CGPoint(x: 260, y: 38))
                    p.closeSubpath()
                    context.fill(p, with: .foreground)
                }
            } else if let asset {
                Image(asset)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "sparkles")
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.08)
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(color ?? Palette.tint(app))
        .accessibilityHidden(true)
    }

    private var asset: String? {
        switch app {
        case "codex": return "CodexMark"
        case "claude": return "ClaudeMark"
        case "deepseek": return "DeepSeekMark"
        default: return nil
        }
    }
}

/// The list's source badge (web .badge): the source name in 11 pt semibold white on its colour, 6 pt corners.
struct SourceBadge: View {
    let app: String
    var catalog: AgentCatalogSnapshot = .current

    var body: some View {
        Text(verbatim: Labels.sourceName(app, catalog: catalog))
            .scaledFont(11, .semibold, relativeTo: .caption2)
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.badge(app), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// The Teleply mark and name (web .brand): 30 pt mark and 17 pt semibold name above 登录; 36 pt and 26 pt on
/// 我的电脑. #111113 on light, white on dark (spec 2.4).
struct BrandHeader: View {
    var home = false
    @ScaledMetric(relativeTo: .headline) private var smallMark: CGFloat = 30
    @ScaledMetric(relativeTo: .title) private var largeMark: CGFloat = 36

    var body: some View {
        HStack(spacing: home ? 12 : 10) {
            Image("TeleplyMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: home ? largeMark : smallMark, height: home ? largeMark : smallMark)
            Text(verbatim: "Teleply")
                .scaledFont(home ? 26 : 17, .semibold, relativeTo: home ? .title : .headline)
                .tracking(home ? -0.7 : -0.3)
        }
        .foregroundStyle(Palette.brandInk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Teleply"))
        .accessibilityAddTraits(.isHeader)
    }
}

/// A full-width note under a title bar (web .connection-note / .notice; Android NoteBar): amber for the
/// connection, red for errors, plain for information, with an optional text button.
struct NoteBar: View {
    enum Tone { case connection, error, info }

    let text: String
    let tone: Tone
    var action: String?
    var actionEnabled = true
    var onAction: () -> Void = {}

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: tone == .info ? "info.circle" : "exclamationmark.triangle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(ink)
                .accessibilityHidden(true)
            Text(LK(text))
                .noteFont()
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            if let action {
                Button(LK(action), action: onAction)
                    .buttonStyle(PillStyle(kind: .text, minHeight: 36))
                    .disabled(!actionEnabled)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        .background(fill)
        .accessibilityElement(children: .combine)
    }

    private var fill: Color {
        switch tone {
        case .connection: return Palette.noteFill
        case .error: return Palette.stopFill
        case .info: return Palette.panel
        }
    }

    private var ink: Color {
        switch tone {
        case .connection: return Palette.noteInk
        case .error: return Palette.danger
        case .info: return Palette.muted
        }
    }
}

/// A short line that comes and goes at the bottom (Android NoticeToast): 归档、恢复、复制… Taps dismiss it.
struct NoticeToast: View {
    let text: String?
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            if let text {
                let words = said(text)
                Text(verbatim: words)
                    .smallBodyFont()
                    .foregroundStyle(Palette.page)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Palette.ink.opacity(0.92), in: Capsule())
                    .padding(.horizontal, 24)
                    .onTapGesture(perform: dismiss)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .accessibilityAddTraits(.isStaticText)
                    .task(id: text) {
                        AccessibilityNotification.Announcement(words).post()
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled { dismiss() }
                    }
            }
        }
        .animation(.easeOut(duration: 0.2), value: text)
    }
}

struct FailureDetails: View {
    let error: String

    var body: some View {
        DisclosureGroup("详细信息") {
            Text(verbatim: said(error))
                .noteFont()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote)
        .padding(.horizontal)
        .id(error)
    }
}
