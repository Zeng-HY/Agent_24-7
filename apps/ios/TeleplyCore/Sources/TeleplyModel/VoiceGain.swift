import Foundation

/// Applies one gain to the whole clip, using the nearest-rank 90th percentile of window RMS.
public func voiceGain(_ samples: [Int16]) -> (samples: [Int16], gainDB: Double) {
    guard !samples.isEmpty else { return (samples, 0) }
    let width = voiceRate / 10
    var levels: [Double] = []
    var peak = 0.0
    for start in stride(from: 0, to: samples.count, by: width) {
        let end = min(start + width, samples.count)
        var energy = 0.0
        for sample in samples[start..<end] {
            let value = Double(sample)
            energy += value * value
            peak = max(peak, abs(value))
        }
        levels.append(sqrt(energy / Double(end - start)))
    }
    levels.sort()
    let speech = levels[levels.count - levels.count / 10 - 1]
    guard speech > 0 else { return (samples, 0) }
    let peakLimit = (0.89 * 32_767.0).rounded(.down)
    let gain = min(3276.8 / speech, pow(10.0, 24.0 / 20.0), peakLimit / peak)
    guard gain >= 1.05 else { return (samples, 0) }
    let amplified = samples.map { Int16(clamping: Int((Double($0) * gain).rounded())) }
    return (amplified, (200 * log10(gain)).rounded() / 10)
}
