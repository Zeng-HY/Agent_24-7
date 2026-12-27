import SwiftUI
import UIKit

// The picture of the menu from the sample, a PNG with a palette, drawn three ways: as it is, prepared by the system, and drawn once into
// colours of its own. The page keeps changing its size, as the first page does when the bar grows; photographs of the screen show which
// of them come out with pieces missing.

struct MenuPage: View {
    @State private var plain: UIImage?
    @State private var prepared: UIImage?
    @State private var own: UIImage?
    @State private var turn = 0

    var body: some View {
        VStack(spacing: 24) {
            row("as it is", plain)
            row("prepared", prepared)
            row("own colours", own)
            Text(verbatim: "\(turn)").font(.system(size: 30, weight: .bold)).monospacedDigit()
        }
        .padding(.bottom, turn % 2 == 0 ? 60 : 240)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(Color(white: 0.94))
        .task {
            let data = DemoDeskPictures.menu
            plain = UIImage(data: data)
            let ready = await UIImage(data: data)?.byPreparingForDisplay()
            Notes.write("prepared by the system", ready == nil ? "no" : "yes", "")
            prepared = ready
            own = await Task.detached(operation: { drawnPicture(data, upTo: 400) }).value
            Notes.write("own colours", own.map { "\($0.size)" } ?? "no", "")
            for _ in 0..<24 {
                try? await Task.sleep(for: .milliseconds(1_000))
                withAnimation(Look.grow) { turn += 1 }
            }
            Notes.done()
        }
    }

    private func row(_ name: String, _ image: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: name).font(.system(size: 13))
            HStack(spacing: 10) {
                ForEach(0..<5, id: \.self) { n in
                    Color(white: 0.8)
                        .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                        .clipped()
                        .frame(width: 46 + CGFloat(n) * 6, height: 46 + CGFloat(n) * 6)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .shadow(color: .black.opacity(0.11), radius: 12, y: 5)
                }
            }
        }
    }
}

nonisolated func drawnPicture(_ data: Data, upTo side: CGFloat) -> UIImage? {
    guard let source = UIImage(data: data), source.size.width > 0, source.size.height > 0 else { return nil }
    let part = min(1, side / max(source.size.width, source.size.height))
    let size = CGSize(width: (source.size.width * part).rounded(), height: (source.size.height * part).rounded())
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in source.draw(in: CGRect(origin: .zero, size: size)) }
}
