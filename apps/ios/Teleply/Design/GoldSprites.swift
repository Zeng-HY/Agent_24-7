import SwiftUI
import UIKit

enum GoldSprites {
    private typealias Stops = [(CGFloat, CGFloat)]
    private static let first: Stops = [(0, 1), (0.12, 0.95), (0.20, 0.55), (0.34, 0.24), (0.60, 0.08), (1, 0)]
    private static let second: Stops = [(0, 1), (0.14, 0.95), (0.24, 0.55), (0.40, 0.24), (0.66, 0.08), (1, 0)]

    static let halo = spot(255, 248, 214, [(0, 0.95), (0.14, 0.62), (0.34, 0.24), (0.66, 0.06), (1, 0)])
    static let day = [
        spot(204, 140, 16, first),
        spot(232, 180, 44, second),
        spot(236, 190, 62, [(0, 0.62), (0.35, 0.50), (0.65, 0.26), (0.85, 0.08), (1, 0)])
    ]
    static let night = [
        spot(255, 226, 140, first),
        spot(240, 190, 70, second),
        spot(231, 191, 67, [(0, 0.5), (0.35, 0.40), (0.65, 0.2), (0.85, 0.06), (1, 0)])
    ]

    private static func spot(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ stops: Stops) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96), format: format)
        return renderer.image { output in
            let colors = stops.map { UIColor(red: r / 255, green: g / 255, blue: b / 255, alpha: $0.1).cgColor }
            let locations = stops.map { $0.0 }
            let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                                      locations: locations)!
            let center = CGPoint(x: 48, y: 48)
            output.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                                endCenter: center, endRadius: 48, options: [])
        }
    }

    static func draw(_ image: GraphicsContext.ResolvedImage, in context: GraphicsContext, rect: CGRect, alpha: Double) {
        var copy = context
        copy.opacity = alpha
        copy.draw(image, in: rect)
    }
}
