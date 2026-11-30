import Foundation

/// One gain for the whole clip before it goes to a transcription service. The speech level is the nearest-rank
/// 90th percentile of 100 ms window RMS, so pauses do not pull it down. The peak is the 99.9th percentile of the
/// absolute samples: a tap or click of a few milliseconds (tapping ✓ to finish is often recorded) does not hold
/// back the whole clip, those few samples clip instead; a loud part longer than that still limits the gain.
public func voiceGain(_ samples: [Int16]) -> (samples: [Int16], gainDB: Double) {
    guard !samples.isEmpty else { return (samples, 0) }
    let width = voiceRate / 10
    var levels: [Double] = []
    var counts = [Int](repeating: 0, count: 32_769)
    for start in stride(from: 0, to: samples.count, by: width) {
        let end = min(start + width, samples.count)
        var energy = 0.0
        for sample in samples[start..<end] {
            let value = Double(sample)
            energy += value * value
            counts[Int(sample.magnitude)] += 1
        }
        levels.append(sqrt(energy / Double(end - start)))
    }
    levels.sort()
    let speech = levels[levels.count - levels.count / 10 - 1]
    guard speech > 0 else { return (samples, 0) }
    // The smallest magnitude with at most 0.1% of the samples above it.
    let allowed = samples.count - Int((Double(samples.count) * 0.999).rounded(.up))
    var peak = 32_768
    var above = 0
    while peak > 0, above + counts[peak] <= allowed {
        above += counts[peak]
        peak -= 1
    }
    guard peak > 0 else { return (samples, 0) }
    let peakLimit = (0.89 * 32_767.0).rounded(.down)
    let gain = min(3276.8 / speech, pow(10.0, 24.0 / 20.0), peakLimit / Double(peak))
    guard gain >= 1.05 else { return (samples, 0) }
    let amplified = samples.map { Int16(clamping: Int((Double($0) * gain).rounded())) }
    return (amplified, (200 * log10(gain)).rounded() / 10)
}
