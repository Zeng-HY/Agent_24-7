import Foundation
import Testing
import TeleplyModel

struct VoiceGainTests {
    private func noise(_ dbFS: Double, windows: Int, seed: inout UInt32) -> [Int16] {
        let target = 32_768 * pow(10.0, dbFS / 20)
        var samples: [Int16] = []
        for _ in 0..<windows {
            let window = (0..<(voiceRate / 10)).map { _ -> Double in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return 2 * Double(seed) / Double(UInt32.max) - 1
            }
            let energy = window.reduce(0.0) { $0 + $1 * $1 }
            let scale = target / sqrt(energy / Double(window.count))
            samples.append(contentsOf: window.map { Int16(clamping: Int(($0 * scale).rounded())) })
        }
        return samples
    }

    @Test func speechLevelsWithPauses() {
        for (inputDB, gainDB, outputDB) in [(-45.0, 24.0, -21.0), (-30.0, 10.0, -20.0), (-15.0, 0.0, -15.0)] {
            var seed: UInt32 = 42
            let speech = noise(inputDB, windows: 2, seed: &seed)
            let clip = speech + Array(repeating: Int16(0), count: 8 * voiceRate / 10)
            let result = voiceGain(clip)
            #expect(result.gainDB == gainDB)
            #expect(result.samples.count == clip.count)
            let energy = result.samples.prefix(speech.count).reduce(0.0) { $0 + Double($1) * Double($1) }
            let measuredDB = 10 * log10(energy / Double(speech.count) / (32768.0 * 32768.0))
            #expect(abs(measuredDB - outputDB) < 0.1)
            if gainDB == 0 { #expect(result.samples == clip) }
        }
    }

    @Test func aShortClickDoesNotHoldBackTheClip() {
        var seed: UInt32 = 42
        var clip = noise(-50, windows: 10, seed: &seed)
        clip[0] = 30_000
        let clicked = voiceGain(clip)
        #expect(clicked.gainDB == 24)
        #expect(clicked.samples.count == clip.count)
        #expect(clicked.samples[0] == .max)
    }

    @Test func aLongerLoudPartLimitsGain() {
        var seed: UInt32 = 42
        var clip = noise(-50, windows: 10, seed: &seed)
        for index in 0..<40 { clip[index] = index % 2 == 0 ? 20_000 : -20_000 }
        let limited = voiceGain(clip)
        #expect(limited.gainDB == 3.3)
        #expect(limited.samples.map { abs(Int($0)) }.max() == 29_162)
    }

    @Test func silenceAndIntegerLimits() {
        let clips: [[Int16]] = [[], Array(repeating: 0, count: voiceRate), [.min, .max], [3200]]
        for clip in clips {
            let result = voiceGain(clip)
            #expect(result.samples == clip)
            #expect(result.gainDB == 0)
        }
        let tail = voiceGain([100])
        #expect(tail.samples == [1585])
        #expect(tail.gainDB == 24)
    }
}
