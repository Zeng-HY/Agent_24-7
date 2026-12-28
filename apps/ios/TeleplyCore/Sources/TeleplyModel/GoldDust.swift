import Foundation

/// The gold dust, worked out apart from the drawing: the design draft's own dust.js (src/dust.js), dot for dot. One step takes the time
/// since the last one and says what stands where; GoldBar.swift draws it.
struct GoldDice: Sendable {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next() -> Double {
        state = (state * 1_664_525 + 1_013_904_223) % 4_294_967_296
        return Double(state) / 4_294_967_296
    }
}

private func clamp(_ x: Double, _ low: Double = 0, _ high: Double = 1) -> Double {
    x.isNaN ? low : max(low, min(high, x))
}

private func smooth(_ from: Double, _ to: Double, _ x: Double) -> Double {
    let part = clamp((x - from) / (to - from))
    return part * part * (3 - 2 * part)
}

/// How a bar stands: 0 … 1 along it, and what else shows in the dust.
public struct GoldLook: Equatable, Sendable {
    public var value: Double
    public var stops: Int
    /// From this stop on the bar is at its top.
    public var peak: Int
    public var held: Bool
    public var fast: Bool

    public init(value: Double, stops: Int, peak: Int, held: Bool, fast: Bool) {
        self.value = clamp(value)
        self.stops = stops
        self.peak = peak
        self.held = held
        self.fast = fast
    }
}

/// Inside the bar and around its knob. The space is a canvas 20 wider than the track on either side and 80 high: the track lies at
/// (20, 22) and is 36 high, the knob's middle at 38 + value × (width − 36).
public struct GoldBarDust: Sendable {
    /// [halo], the light around the nearest quarter, and [tail], behind each of Fast's, are lengths; 0: none.
    public struct Dot: Equatable, Sendable {
        public let index: Int
        public let x, y, radius, alpha, halo, haloAlpha, tail, tailAlpha: Double
    }

    /// Round the knob; the light one on gold (and everywhere in the dark look), the dark one on the page.
    public struct Orb: Equatable, Sendable {
        public let index: Int
        public let x, y, radius, alpha: Double
        public let onGold: Bool
    }

    /// One stop of the deeper gold of a bar at its top, from the track's left edge to the knob's middle; 0 … 255.
    public struct Metal: Equatable, Sendable {
        public let at: Double
        public let red, green, blue: Int
    }

    public struct Frame: Equatable, Sendable {
        public var dots: [Dot] = []
        public var orbs: [Orb] = []
        public var metal: [Metal] = []
        public init() {}
    }

    /// [depth]: the near ones are big, bright and quick. [turn]: which of them come out first.
    private struct Grain { var x, y: Double; let depth, phase, pace, turn: Double }
    private struct Moon { var angle: Double; let outer: Bool; let size: Double }

    public private(set) var time = 0.0
    /// 0 … 1, each following the look a little later: a finger on the bar, Fast, the top.
    public private(set) var heat = 0.0
    public private(set) var fast = 0.0
    public private(set) var top = 0.0
    private var grains: [Grain] = []
    private var moons: [Moon] = []

    public init() {
        var dice = GoldDice(11)
        for i in 0..<140 {
            let x = (Double(i) + 0.7 * dice.next()) / 140
            let y = dice.next(), depth = dice.next(), phase = dice.next() * 6.28, pace = 0.5 + dice.next(), turn = dice.next()
            grains.append(Grain(x: x, y: y, depth: depth, phase: phase, pace: pace, turn: turn))
        }
        for i in 0..<20 {
            let angle = (Double(i / 2) + Double(i % 2) * 0.5) / 10 * 6.283 + dice.next() * 0.42
            moons.append(Moon(angle: angle, outer: i % 2 == 1, size: 0.4 + dice.next() * 0.6))
        }
    }

    /// [settled]: at once as it will be, without the short way there.
    public mutating func step(_ dt: Double, _ look: GoldLook, width: Double, settled: Bool = false) -> Frame {
        let follow = settled || time == 0 ? 1 : 1 - pow(0.001, dt)
        let at = look.value * Double(look.stops - 1)
        heat += ((look.held ? 1 : 0) - heat) * follow
        fast += ((look.fast ? 1 : 0) - fast) * follow
        top += (clamp(at - Double(look.peak) + 1) - top) * follow
        time += dt
        var frame = Frame()
        guard width > 36 else { return frame }

        let left = 20.0, upper = 22.0, radius = 18.0, height = 36.0, t = time
        let knob = left + radius + look.value * (width - 2 * radius), middle = upper + height / 2
        if top > 0.02 { frame.metal = metal(knob - left, width) }

        let many = clamp(0.14 + 0.62 * look.value * look.value + 0.30 * heat + 0.24 * top)
        let speed = 0.011 + 0.045 * heat + 0.085 * fast + 0.020 * top
        for i in grains.indices where grains[i].turn <= many {
            let near = 0.35 + grains[i].depth * 0.9
            grains[i].x += dt * speed * near * grains[i].pace
            if grains[i].x > 1 {
                grains[i].x = (grains[i].x - 1).truncatingRemainder(dividingBy: 1)
                grains[i].y = (grains[i].y * 7.13 + 0.37).truncatingRemainder(dividingBy: 1)
            }
            let grain = grains[i], x = left + grain.x * width
            if x > knob { continue }
            let pull = clamp(1 - (knob - x) / 110), strength = pull * pull * max(heat, top * 0.7)
            let rest = upper + 4.5 + grain.y * (height - 9) + sin(t * (0.9 + grain.pace) + grain.phase) * 2.2 * near
            let y = rest + (middle - rest) * strength * 0.4
            let r = (0.38 + 0.95 * grain.depth * grain.depth * grain.depth) * (1 + 0.35 * strength)
            let a = clamp((0.38 + 0.6 * grain.depth) * (0.70 + 0.30 * sin(t * 2.1 * grain.pace + grain.phase)) * (1 + 0.6 * strength))
            let tailed = fast > 0.05 && grain.depth > 0.35, bright = grain.depth > 0.88, lit = grain.depth > 0.74
            frame.dots.append(Dot(index: i, x: x, y: y, radius: r, alpha: a,
                                  halo: lit ? r * (bright ? 5.2 : 4) : 0, haloAlpha: lit ? clamp(a * (bright ? 0.95 : 0.6)) : 0,
                                  tail: tailed ? (5 + 13 * near) * fast : 0, tailAlpha: tailed ? a * 0.5 : 0))
        }

        let around = max(top, heat * 0.75)
        guard around > 0.03 else { return frame }
        let reach = 22 * (1 + 0.22 * heat)
        for i in moons.indices {
            moons[i].angle += dt * (1.1 + 2.1 * fast + 1.1 * heat) * (moons[i].outer ? 1 : 0.8)
            let moon = moons[i], tilt = moon.outer ? 0.52 : -0.42
            let dx = cos(moon.angle) * reach * 1.32, dy = sin(moon.angle) * reach * 0.44
            let x = knob + dx * cos(tilt) - dy * sin(tilt), y = middle + dx * sin(tilt) + dy * cos(tilt)
            let far = hypot(x - knob, y - middle)
            // Behind the knob.
            if far < reach + 0.6 && sin(moon.angle) < 0 { continue }
            let deep = 0.5 + 0.5 * sin(moon.angle)
            let a = around * (0.35 + 0.6 * deep) * clamp((far - reach * 0.92) / 3)
            if a < 0.04 { continue }
            frame.orbs.append(Orb(index: i, x: x, y: y, radius: (0.55 + 0.80 * moon.size) * (0.65 + 0.5 * deep), alpha: a,
                                  onGold: x < knob && y > upper && y < upper + height))
        }
        return frame
    }

    /// Deeper toward the knob, and three lights that move on slowly.
    private func metal(_ length: Double, _ width: Double) -> [Metal] {
        let waves = (0..<3).map { (time * 0.10 + Double($0) / 3).truncatingRemainder(dividingBy: 1) * (width + 150) - 60 }
        return (0...48).map { i in
            let at = Double(i) / 48, x = at * length, deep = 0.82 * pow(at, 2.7) * top
            var light = 0.0
            for wave in waves {
                let near = clamp(1 - abs(x - wave) / 84)
                light = max(light, near * near * (3 - 2 * near) * 0.40 * top * clamp((wave + 20) / 110))
            }
            func mix(_ gold: Double, _ dark: Double, _ bright: Double) -> Int {
                let base = gold + (dark - gold) * deep
                return Int((base + (bright - base) * light).rounded(.toNearestOrAwayFromZero))
            }
            return Metal(at: at, red: mix(231, 194, 255), green: mix(191, 116, 231), blue: mix(67, 2, 146))
        }
    }

    /// For 减弱动态效果 and pictures: one moment, always the same.
    public static func still(_ look: GoldLook, width: Double) -> Frame {
        var dust = GoldBarDust()
        dust.time = 2.2
        return dust.step(0.0001, look, width: width, settled: true)
    }
}

public struct GoldBox: Equatable, Sendable {
    public let left, top, right, bottom: Double

    public init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }
}

/// What rises from the bar of the main page. The space is as wide as the page; the bar's top edge is 221 below its own.
public struct GoldHazeDust: Sendable {
    /// [tone]: 0 and 1 are the two golds, 2 the few near ones that are out of focus.
    public struct Dot: Equatable, Sendable {
        public let index: Int
        public let x, y, radius, alpha: Double
        public let tone: Int
    }

    /// [words]: what the dust goes round, the model's name above all. [low]: where the rows above end; the dust is gone by then.
    public struct Place: Equatable, Sendable {
        public var width: Double
        public var words: [GoldBox]
        public var low: Double

        public init(width: Double, words: [GoldBox], low: Double) {
            self.width = width
            self.words = words
            self.low = low
        }
    }

    private struct Mote {
        var rest: Double
        var on = false
        var way = 0.0
        var x = 0.0, height = 1.0, speed = 0.0, depth = 0.0, phase = 0.0, sway = 0.0, slow = 0.0, blink = 0.0
        var tone = 0
    }

    public private(set) var time = 0.0
    public private(set) var heat = 0.0
    private var dice = GoldDice(29)
    private var motes: [Mote] = []

    /// It already floats when the page opens.
    public init(_ look: GoldLook) {
        for _ in 0..<130 { motes.append(Mote(rest: dice.next() * 5)) }
        let count = wanted(look.value)
        for i in motes.indices where Double(i) < count && dice.next() < 0.88 {
            begin(i, look.value)
            motes[i].way = dice.next()
        }
    }

    private func wanted(_ value: Double) -> Double { Double(motes.count) * clamp(0.05 + 0.80 * value * value + 0.15 * heat) }

    private mutating func begin(_ i: Int, _ value: Double) {
        var mote = Mote(rest: motes[i].rest)
        mote.on = true
        mote.x = 18 + dice.next() * max(0, value * 368)
        mote.height = 26 + 190 * pow(dice.next(), 2.1)
        mote.speed = 8 + 12 * dice.next()
        mote.depth = dice.next()
        mote.tone = dice.next() > 0.45 ? 1 : 0
        mote.phase = dice.next() * 6.28
        mote.sway = 3 + 9 * dice.next()
        mote.slow = 0.35 + 0.55 * dice.next()
        mote.blink = 1.4 + 1.8 * dice.next()
        motes[i] = mote
    }

    public mutating func step(_ dt: Double, _ look: GoldLook, _ place: Place, settled: Bool = false) -> [Dot] {
        time += dt
        heat += ((look.held ? 1 : 0) - heat) * (settled ? 1 : 1 - pow(0.01, dt))
        guard place.width > 0 else { return [] }
        let u = place.width / 440, left = 18.0, line = 221 + 7 * u, count = wanted(look.value)
        // On a low screen it rises less.
        let room = clamp((line - place.low) / (216 * u), 0.2)
        var dots: [Dot] = []
        for i in motes.indices {
            guard motes[i].on else {
                motes[i].rest -= dt
                if motes[i].rest <= 0 && Double(i) < count { begin(i, look.value) }
                continue
            }
            motes[i].way += dt * motes[i].speed * (1 + 0.9 * heat) / motes[i].height
            if motes[i].way >= 1 {
                motes[i].on = false
                motes[i].rest = dice.next() * 1.2
                continue
            }
            let mote = motes[i], up = 1 - pow(1 - mote.way, 1.5)
            let x = left + (mote.x + sin(time * mote.slow + mote.phase) * mote.sway * (0.3 + mote.way) + mote.way * 6) * u
            let y = line - up * mote.height * u * room
            let seen = smooth(0, 0.10, mote.way) * (1 - smooth(0.45, 1, mote.way)) * (0.72 + 0.28 * sin(time * mote.blink + mote.phase))
                * clear(x, y, place.words, u)
            if seen < 0.01 { continue }
            let near = mote.depth > 0.93
            dots.append(Dot(index: i, x: x, y: y,
                            radius: (near ? 4.5 + 50 * (mote.depth - 0.93) : 1.9 + 4.7 * pow(mote.depth / 0.93, 3)) * u,
                            alpha: near ? seen * 0.42 : seen * (0.55 + 0.45 * mote.depth), tone: near ? 2 : mote.tone))
        }
        return dots
    }

    private func clear(_ x: Double, _ y: Double, _ words: [GoldBox], _ u: Double) -> Double {
        var left = 1.0
        for box in words {
            let away = hypot(max(box.left - x, 0, x - box.right), max(box.top - y, 0, y - box.bottom))
            left = min(left, smooth(u, 12 * u, away))
        }
        return left
    }

    public static func still(_ look: GoldLook, _ place: Place) -> [Dot] {
        var dust = GoldHazeDust(look)
        return dust.step(1.0 / 30, look, place, settled: true)
    }
}
