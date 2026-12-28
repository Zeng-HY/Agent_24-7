import Foundation
import Testing
@testable import TeleplyModel

/// The dust of the gold bar is the draft's, dot for dot: same dice, same paths, same light (GoldDustNumbers.swift).
struct GoldDustTests {
    private struct File: Decodable {
        let W: Double
        let DT: Double
        let bars: [Bar]
        let hazes: [Haze]
    }
    private struct Look: Decodable {
        let v: Double
        let of: Int
        let fast: Bool
        let held: Bool
        /// Every assistant's highest level is the top; Codex has 一直做 behind it.
        var gold: GoldLook { GoldLook(value: v, stops: of, peak: of >= 7 ? 5 : of - 1, held: held, fast: fast) }
    }
    private struct Bar: Decodable {
        let name: String
        let out: [Out]
        struct Out: Decodable {
            let look: Look
            let steps: Int
            let still: Bool
            let t: Double
            let heat: Double
            let fast: Double
            let top: Double
            let dots: [[Double]]
            let orbs: [[Double]]
            let metal: [[Double]]
        }
    }
    private struct Haze: Decodable {
        let name: String
        let low: Double
        let words: [[Double]]
        let out: [Out]
        struct Out: Decodable {
            let look: Look
            let steps: Int
            let still: Bool
            let t: Double
            let heat: Double
            let dots: [[Double]]
        }
    }

    private func numbers() throws -> File { try JSONDecoder().decode(File.self, from: Data(goldDustNumbers.utf8)) }

    /// The same rows in the same order, every number within a ten-thousandth.
    private func same(_ mine: [[Double]], _ draft: [[Double]], _ what: String) {
        #expect(mine.count == draft.count, "\(what): \(mine.count) instead of \(draft.count)")
        for (a, b) in zip(mine, draft) {
            let off = a.count != b.count || zip(a, b).contains { abs($0 - $1) > 1e-4 }
            if off { Issue.record("\(what): \(a) instead of \(b)"); return }
        }
    }

    @Test func theBarDrawsWhatTheDraftDraws() throws {
        let file = try numbers()
        for bar in file.bars {
            var dust = GoldBarDust()
            for (at, out) in bar.out.enumerated() {
                let what = "\(bar.name) \(at)"
                var frame = GoldBarDust.Frame()
                if out.still {
                    frame = GoldBarDust.still(out.look.gold, width: file.W)
                } else {
                    for _ in 0..<out.steps { frame = dust.step(file.DT, out.look.gold, width: file.W) }
                    #expect(abs(dust.time - out.t) < 1e-4 && abs(dust.heat - out.heat) < 1e-4, "\(what)")
                    #expect(abs(dust.fast - out.fast) < 1e-4 && abs(dust.top - out.top) < 1e-4, "\(what)")
                }
                same(frame.dots.map { [Double($0.index), $0.x, $0.y, $0.radius, $0.alpha, $0.halo, $0.haloAlpha, $0.tail, $0.tailAlpha] },
                     out.dots, what + " dots")
                same(frame.orbs.map { [Double($0.index), $0.x, $0.y, $0.radius, $0.alpha, $0.onGold ? 1 : 0] }, out.orbs, what + " orbs")
                same(frame.metal.map { [$0.at, Double($0.red), Double($0.green), Double($0.blue)] }, out.metal, what + " metal")
            }
        }
    }

    @Test func theHazeDrawsWhatTheDraftDraws() throws {
        let file = try numbers()
        for haze in file.hazes {
            let place = GoldHazeDust.Place(width: 440, words: haze.words.map { GoldBox(left: $0[0], top: $0[1], right: $0[2], bottom: $0[3]) },
                                           low: haze.low)
            guard let first = haze.out.first else { continue }
            var dust = GoldHazeDust(first.look.gold)
            for (at, out) in haze.out.enumerated() {
                var dots: [GoldHazeDust.Dot] = []
                if out.still {
                    dots = GoldHazeDust.still(out.look.gold, place)
                } else {
                    for _ in 0..<out.steps { dots = dust.step(file.DT, out.look.gold, place) }
                    #expect(abs(dust.time - out.t) < 1e-4 && abs(dust.heat - out.heat) < 1e-4, "\(haze.name) \(at)")
                }
                same(dots.map { [Double($0.index), $0.x, $0.y, $0.radius, $0.alpha, Double($0.tone)] }, out.dots, "\(haze.name) \(at)")
            }
        }
    }

    /// Nothing may come out broken when a frame is late, the page is small or the bar has not said yet where it stands.
    @Test func oddFramesStayInBounds() {
        var dust = GoldBarDust()
        for (dt, value) in [(0.0, 0.0), (5.0, 1.0), (0.016, -1.0), (0.016, 2.0), (0.016, .nan)] {
            let frame = dust.step(dt, GoldLook(value: value, stops: 3, peak: 2, held: true, fast: true), width: 300)
            #expect(frame.dots.allSatisfy { $0.x >= 20 && $0.x <= 320 && (0...1).contains($0.alpha) && $0.y > 0 && $0.y < 80 })
        }
        let empty = dust.step(0.016, GoldLook(value: 1, stops: 1, peak: 0, held: false, fast: false), width: 0)
        #expect(empty.dots.isEmpty && empty.orbs.isEmpty)
        var haze = GoldHazeDust(GoldLook(value: 1, stops: 3, peak: 2, held: false, fast: false))
        let place = GoldHazeDust.Place(width: 0, words: [], low: 0)
        #expect(haze.step(0.016, GoldLook(value: 1, stops: 3, peak: 2, held: false, fast: false), place).isEmpty)
    }
}
