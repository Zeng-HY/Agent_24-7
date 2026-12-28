#if DEBUG
import SwiftUI
import TeleplyModel

private struct PaperSamples: View {
    private let kinds = ["word", "excel", "ppt", "pdf", "web", "text", "code", "pack", "film", "sound", "file"]
    private let sample = DeskMade(name: "Field notes.docx", path: "Field notes.docx", kind: "word", size: 12_800)

    private var faces: [PaperFace] {
        kinds.map { PaperFace.file(kind: $0) } + [
            .picture(key: "preview", n: 0, at: 0), .number(value: "3", unit: "km"),
            .number(value: "1234", unit: "days"), .number(value: "4,318", unit: "pages"), .letter(paperLetter("Field"))
        ]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(faces.indices, id: \.self) { index in
                    sheets(faces[index])
                }
                HStack(spacing: 12) {
                    AgentDisc(app: "codex")
                    AgentDisc(app: "claude", size: 34, ring: .ask, onBlack: true)
                    AgentDisc(app: "deepseek", size: 30, ring: .turning)
                    AgentDisc(app: "antigravity", size: 60, ring: .part(0.6))
                    AgentDisc(app: "codex", size: 36, ring: .fresh)
                }
                MadeChip(file: sample) {}
                MadeCard(file: sample) {}
                MadeCard(file: DeskMade(name: "Hills.png", path: "Hills.png", kind: "picture"), picture: { photo }) {}
                MadeCard(file: DeskMade(name: "Notes", path: "Notes", kind: "more", count: 3)) {}
            }
            .padding()
        }
        .background(Look.desk)
    }

    private func sheets(_ face: PaperFace) -> some View {
        HStack(spacing: 36) {
            PaperView(face: face, name: "Field", app: "claude", fresh: true, picture: { _, _ in photo })
            PaperView(face: face, name: "Field", app: "codex", size: .tile, stacked: true, picture: { _, _ in photo })
            PaperView(face: face, name: "Field", app: "antigravity", size: .title, picture: { _, _ in photo })
        }
    }

    private var photo: Data? {
        let sample = Canvas { context, _ in
            context.fill(Path(ellipseIn: CGRect(x: 29, y: 7, width: 12, height: 12)), with: .color(Look.solid(0xFFF3D6)))
            var hills = Path()
            hills.move(to: CGPoint(x: 0, y: 34))
            hills.addLines([CGPoint(x: 13, y: 20), CGPoint(x: 22, y: 30), CGPoint(x: 30, y: 23),
                            CGPoint(x: 48, y: 40), CGPoint(x: 48, y: 48), CGPoint(x: 0, y: 48)])
            context.fill(hills, with: .color(Look.solid(0x4B7D8C)))
        }
        .frame(width: 48, height: 48)
        .background(Look.solid(0xF2C27C))
        let renderer = ImageRenderer(content: sample)
        renderer.scale = 8
        return renderer.uiImage?.pngData()
    }
}

#Preview("Light") { PaperSamples().preferredColorScheme(.light) }
#Preview("Dark") { PaperSamples().preferredColorScheme(.dark) }
#endif
