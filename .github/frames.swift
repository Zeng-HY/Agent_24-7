// swift frames.swift <film> <folder> <pictures a second> <width> <name>: the film's pictures that differ from the one kept before, named by their time.
import AppKit
import AVFoundation

let given = CommandLine.arguments
let film = AVURLAsset(url: URL(fileURLWithPath: given[1]))
let folder = URL(fileURLWithPath: given[2])
let step = 1 / (Double(given[3]) ?? 5)
let width = Double(given[4]) ?? 330
let name = given.count > 5 ? given[5].lowercased() : "motion"

let maker = AVAssetImageGenerator(asset: film)
maker.appliesPreferredTrackTransform = true
maker.maximumSize = CGSize(width: width, height: 0)
maker.requestedTimeToleranceBefore = CMTime(seconds: step / 2, preferredTimescale: 600)
maker.requestedTimeToleranceAfter = CMTime(seconds: step / 2, preferredTimescale: 600)

/// The picture as 40 by 87 grey points.
func points(_ picture: CGImage) -> [UInt8] {
    var values = [UInt8](repeating: 0, count: 40 * 87)
    values.withUnsafeMutableBytes { room in
        let space = CGColorSpaceCreateDeviceGray()
        guard let sheet = CGContext(data: room.baseAddress, width: 40, height: 87, bitsPerComponent: 8, bytesPerRow: 40, space: space,
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        sheet.draw(picture, in: CGRect(x: 0, y: 0, width: 40, height: 87))
    }
    return values
}

let length = try await film.load(.duration).seconds
var last: [UInt8] = []
var kept = 0
var time = 0.0
while time < length, kept < 700 {
    defer { time += step }
    guard let picture = try? await maker.image(at: CMTime(seconds: time, preferredTimescale: 600)).image else { continue }
    let now = points(picture)
    let changed = last.isEmpty ? 3480 : zip(last, now).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 10 ? 1 : 0) }
    guard changed > 6 else { continue }
    last = now
    let data = NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
    try data?.write(to: folder.appendingPathComponent(name + String(format: "-%06.1f.jpg", time)))
    kept += 1
}
print("\(kept) pictures from \(Int(length)) seconds")
