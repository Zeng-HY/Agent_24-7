import SwiftUI
import TeleplyModel
import UIKit

private func bounds(_ x: Double, _ y: Double, _ radius: Double) -> CGRect {
    CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)
}

/// Outlives the drawing. The first step starts settled, so a bar never opens flat and grows deep.
private final class GoldBarStory {
    private var dust: GoldBarDust?
    private var last: Date?

    func step(to now: Date, _ look: GoldLook, _ width: CGFloat, moving: Bool) -> GoldBarDust.Frame {
        var dust = self.dust ?? GoldBarDust()
        let dt = last.map { min(0.05, max(0, now.timeIntervalSince($0))) } ?? 0
        last = now
        let frame = dust.step(moving ? dt : 0, look, width: Double(width))
        self.dust = dust
        return frame
    }
}

struct GoldFace: View, nonisolated Animatable {
    var value: CGFloat
    let width: CGFloat
    let stops: Int
    let peak: Int
    let fast: Bool
    let goal: Bool
    let held: Bool
    let pending: Bool
    /// False when the computer did not say which level it is.
    let known: Bool

    nonisolated var animatableData: CGFloat {
        get { value }
        set { value = newValue }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.homeAnimating) private var animate
    @Environment(\.scenePhase) private var scenePhase
    @State private var seen = false
    @State private var story = GoldBarStory()

    var body: some View {
        let calm = reduced || LaunchOptions.stillDust
        let moving = known && !calm && animate && scenePhase == .active && seen
        let look = GoldLook(value: value, stops: stops, peak: peak, held: held, fast: fast)
        ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !moving)) { time in
                Canvas { context, _ in
                    track(context)
                    guard known else { return }
                    let frame = calm ? GoldBarDust.still(look, width: width) : story.step(to: time.date, look, width, moving: moving)
                    gold(context, frame)
                }
            }
            .frame(width: width + 40, height: 80)
            .offset(x: -20, y: -16)
            .allowsHitTesting(false)
            knob.offset(x: 18 + value * (width - 36) - 22, y: 2)
        }
        .frame(width: width, height: 48, alignment: .topLeading)
        .onAppear { seen = true }
        .onDisappear { seen = false }
    }

    private func track(_ context: GraphicsContext) {
        let slot = Path(roundedRect: CGRect(x: 20, y: 22, width: width, height: 36), cornerRadius: 18)
        context.fill(slot, with: .color(HomeInk.track))
        let tick = scheme == .dark ? Color.white.opacity(0.22) : Color(red: 17/255, green: 17/255, blue: 19/255).opacity(0.18)
        for i in 0..<stops {
            let t = CGFloat(i) / CGFloat(max(1, stops - 1))
            guard t > value + 0.02 else { continue }
            context.fill(Path(ellipseIn: bounds(38 + t * (width - 36), 40, 2)), with: .color(tick))
        }
    }

    private func gold(_ context: GraphicsContext, _ frame: GoldBarDust.Frame) {
        let x = 38 + value * (width - 36)
        var mask = Path()
        mask.move(to: CGPoint(x: 38, y: 22))
        mask.addLine(to: CGPoint(x: x, y: 22))
        mask.addLine(to: CGPoint(x: x, y: 58))
        mask.addLine(to: CGPoint(x: 38, y: 58))
        mask.addArc(center: CGPoint(x: 38, y: 40), radius: 18, startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
        mask.closeSubpath()
        var inside = context
        inside.clip(to: mask)
        let rect = Path(CGRect(x: 20, y: 22, width: x - 20, height: 36))
        if frame.metal.isEmpty {
            inside.fill(rect, with: .color(Gilt.gold))
        } else {
            let colors = frame.metal.map { metal in
                let color = Color(red: Double(metal.red) / 255, green: Double(metal.green) / 255, blue: Double(metal.blue) / 255)
                return Gradient.Stop(color: color, location: metal.at)
            }
            inside.fill(rect, with: .linearGradient(Gradient(stops: colors), startPoint: CGPoint(x: 20, y: 0),
                                                   endPoint: CGPoint(x: x, y: 0)))
        }

        let light = Color(red: 1, green: 250/255, blue: 228/255)
        let amber = Color(red: 208/255, green: 146/255, blue: 18/255)
        let white = Color(red: 1, green: 254/255, blue: 247/255)
        let halo = inside.resolve(Image(uiImage: GoldSprites.halo))
        for dot in frame.dots {
            if dot.tail > 0 {
                let start = CGPoint(x: dot.x - dot.tail, y: dot.y)
                var tail = Path()
                tail.move(to: start)
                tail.addLine(to: CGPoint(x: dot.x, y: dot.y - dot.radius * 0.85))
                tail.addLine(to: CGPoint(x: dot.x, y: dot.y + dot.radius * 0.85))
                tail.closeSubpath()
                let fade = Gradient(colors: [light.opacity(0), light.opacity(dot.tailAlpha)])
                inside.fill(tail, with: .linearGradient(fade, startPoint: start, endPoint: CGPoint(x: dot.x, y: dot.y)))
            }
            if dot.halo > 0 {
                GoldSprites.draw(halo, in: inside, rect: bounds(dot.x, dot.y, dot.halo), alpha: dot.haloAlpha)
            }
            inside.fill(Path(ellipseIn: bounds(dot.x, dot.y, dot.radius)), with: .color(white.opacity(dot.alpha)))
        }
        for orb in frame.orbs {
            let color = orb.onGold || scheme == .dark ? light : amber
            context.fill(Path(ellipseIn: bounds(orb.x, orb.y, orb.radius)), with: .color(color.opacity(orb.alpha)))
        }
    }

    private var knob: some View {
        Circle().fill(.white)
            .frame(width: 44, height: 44)
            .overlay {
                Circle().inset(by: -0.3).stroke(Color(red: 24/255, green: 22/255, blue: 16/255).opacity(0.10), lineWidth: 0.6)
            }
            .overlay {
                if pending {
                    Circle().fill(.black)
                    Image(systemName: "checkmark").font(.body.bold()).foregroundStyle(.white)
                } else if !known {
                    Image(systemName: "minus").font(.caption).foregroundStyle(.gray)
                } else if goal {
                    Image(systemName: "infinity").font(.system(size: 17, weight: .bold)).foregroundStyle(Look.solid(0x111113))
                } else if fast {
                    Image(systemName: "bolt.fill").font(.system(size: 15)).foregroundStyle(Look.solid(0xB98411))
                }
            }
            .shadow(color: .black.opacity(0.10), radius: 1, y: 1)
            .shadow(color: .black.opacity(0.17), radius: 7, y: 5)
            .scaleEffect(held && !reduced ? 1.22 : 1)
            .animation(.timingCurve(0.22, 0.8, 0.24, 1, duration: 0.25), value: held)
    }
}

private final class GoldHazeStory {
    private var dust: GoldHazeDust?
    private var last: Date?

    func step(to now: Date, _ look: GoldLook, _ place: GoldHazeDust.Place, moving: Bool) -> [GoldHazeDust.Dot] {
        // The rail may still be writing its initial value on the first draw.
        let previous = last
        last = now
        guard let previous else { return [] }
        var dust = self.dust ?? GoldHazeDust(look)
        let dt = min(0.05, max(0, now.timeIntervalSince(previous)))
        let dots = dust.step(moving ? dt : 0, look, place)
        self.dust = dust
        return dots
    }
}

/// The bar's top is 221 points below the top of this canvas.
struct GoldHaze: View {
    let pull: GoldPull
    let width: CGFloat
    let words: [CGRect]
    let low: CGFloat

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.homeAnimating) private var animate
    @Environment(\.scenePhase) private var scenePhase
    @State private var seen = false
    @State private var story = GoldHazeStory()

    var body: some View {
        let calm = reduced || LaunchOptions.stillDust
        let moving = !calm && animate && scenePhase == .active && seen
        let look = GoldLook(value: pull.value, stops: 2, peak: 1, held: pull.held, fast: false)
        let boxes = words.map { GoldBox(left: $0.minX, top: $0.minY, right: $0.maxX, bottom: $0.maxY) }
        let place = GoldHazeDust.Place(width: width, words: boxes, low: low)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !moving)) { time in
            Canvas { context, _ in
                let dots = calm ? GoldHazeDust.still(look, place) : story.step(to: time.date, look, place, moving: moving)
                let sprites = scheme == .dark ? GoldSprites.night : GoldSprites.day
                let images = sprites.map { context.resolve(Image(uiImage: $0)) }
                for dot in dots {
                    GoldSprites.draw(images[dot.tone], in: context, rect: bounds(dot.x, dot.y, dot.radius), alpha: dot.alpha)
                }
            }
        }
        .frame(width: width, height: 240)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { seen = true }
        .onDisappear { seen = false }
    }
}

/// Each appearance shares one task, including its finished image.
@MainActor
private enum WarmLight {
    static let day = make(238, 196, 74)
    static let night = make(231, 180, 50)

    private static func make(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Task<Image?, Never> {
        let width = 1080, height = 512
        let pixels = Task.detached(priority: .utility) {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            var state: UInt32 = 5
            func random() -> Double {
                state = state &* 1_664_525 &+ 1_013_904_223
                return Double(state) / 4_294_967_296
            }
            for y in 0..<height {
                let b = (Double(y) + 0.5) / Double(height) * 2 - 1
                for x in 0..<width {
                    let a = (Double(x) + 0.5) / Double(width) * 2 - 1
                    let q = a * a + b * b
                    guard q < 1 else { continue }
                    // Triangular noise keeps the faint outer edge from banding.
                    let alpha = 255 * pow(1 - q, 2.8) + (random() + random() - 1) * 6
                    let i = (y * width + x) * 4
                    bytes[i] = red
                    bytes[i + 1] = green
                    bytes[i + 2] = blue
                    bytes[i + 3] = UInt8(clamping: Int(alpha.rounded(.toNearestOrEven)))
                }
            }
            return bytes
        }
        return Task { @MainActor in
            let bytes = await pixels.value
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
            else { return nil }
            return Image(decorative: image, scale: 2, orientation: .up)
        }
    }
}

struct GoldGlow: View {
    let pull: GoldPull
    let width: CGFloat

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var image: Image?
    @State private var appearance: ColorScheme?

    var body: some View {
        let u = width / 440
        let v = pull.value
        Color.clear
            .frame(width: width, height: 300)
            .overlay(alignment: .bottomLeading) {
                if appearance == scheme, let image {
                    image.resizable()
                        .frame(width: (140 + 400 * v) * u, height: (140 + 116 * v) * u)
                        .opacity(0.05 + 0.17 * v * v)
                        .offset(x: (2.4 * v - 34) * u, y: -(21 - 58 * v) * u)
                        .frame(width: width, height: 300, alignment: .bottomLeading)
                        .animation(reduced || pull.held ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: 0.28), value: v)
                }
            }
            .task(id: scheme) {
                let task = scheme == .dark ? WarmLight.night : WarmLight.day
                let result = await task.value
                guard !Task.isCancelled else { return }
                image = result
                appearance = scheme
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct StarsIcon: View {
    var size: CGFloat = 21

    var body: some View {
        StarsIconPath()
            .stroke(style: StrokeStyle(lineWidth: 1.9 * size / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

nonisolated private struct StarsIconPath: Shape {
    func path(in rect: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width / 24, y: rect.minY + y * rect.height / 24)
        }
        var p = Path()
        p.move(to: at(10, 5.2))
        p.addCurve(to: at(17.5, 12.8), control1: at(10.65, 9.9), control2: at(12.9, 12.2))
        p.addCurve(to: at(10, 20.4), control1: at(12.9, 13.4), control2: at(10.65, 15.7))
        p.addCurve(to: at(2.5, 12.8), control1: at(9.35, 15.7), control2: at(7.1, 13.4))
        p.addCurve(to: at(10, 5.2), control1: at(7.1, 12.2), control2: at(9.35, 9.9))
        p.closeSubpath()
        p.move(to: at(18.9, 2.6))
        p.addLine(to: at(18.9, 7.8))
        p.move(to: at(16.3, 5.2))
        p.addLine(to: at(21.5, 5.2))
        return p
    }
}

struct OpenedFolderIcon: View {
    var size: CGFloat = 22

    var body: some View {
        OpenedFolderIconPath()
            .stroke(style: StrokeStyle(lineWidth: 1.9 * size / 24, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

nonisolated private struct OpenedFolderIconPath: Shape {
    func path(in rect: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width / 24, y: rect.minY + y * rect.height / 24)
        }
        var p = Path()
        p.move(to: at(2.6, 15.8))
        p.addLine(to: at(2.6, 6.4))
        p.addCurve(to: at(4.9, 4.1), control1: at(2.6, 5.13), control2: at(3.63, 4.1))
        p.addLine(to: at(8.4, 4.1))
        p.addCurve(to: at(10, 4.7), control1: at(9, 4.1), control2: at(9.6, 4.3))
        p.addLine(to: at(11, 5.6))
        p.addCurve(to: at(12.6, 6.2), control1: at(11.4, 6), control2: at(12, 6.2))
        p.addLine(to: at(17.2, 6.2))
        p.addCurve(to: at(19.5, 8.2), control1: at(18.36, 6.19), control2: at(19.35, 7.05))
        p.addLine(to: at(19.5, 9.6))
        p.move(to: at(4.7, 19.8))
        p.addLine(to: at(17.7, 19.8))
        p.addCurve(to: at(19.9, 18.2), control1: at(18.7, 19.8), control2: at(19.59, 19.16))
        p.addLine(to: at(21.6, 12.7))
        p.addCurve(to: at(21.41, 11.34), control1: at(21.76, 12.24), control2: at(21.69, 11.74))
        p.addCurve(to: at(20.2, 10.7), control1: at(21.14, 10.94), control2: at(20.68, 10.7))
        p.addLine(to: at(8.6, 10.7))
        p.addCurve(to: at(6.4, 12.3), control1: at(7.6, 10.7), control2: at(6.71, 11.34))
        p.addLine(to: at(4.1, 18.5))
        p.addCurve(to: at(3.13, 18.52), control1: at(3.8, 18.67), control2: at(3.43, 18.68))
        p.addCurve(to: at(2.6, 17.7), control1: at(2.82, 18.35), control2: at(2.62, 18.05))
        return p
    }
}
