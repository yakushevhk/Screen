import AVFoundation
import CoreGraphics
import Foundation

struct HoverChange: Codable, Hashable {
    var time: Double
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var score: Double
}

enum CursorHoverAnalyzer {
    static func detectHoverChanges(url: URL, duration: Double, sampleInterval: Double? = nil, maximumSamples: Int = 180) async throws -> [HoverChange] {
        try await Task.detached(priority: .userInitiated) {
            try detectSynchronously(url: url, duration: duration, sampleInterval: sampleInterval, maximumSamples: maximumSamples)
        }.value
    }

    private static func detectSynchronously(url: URL, duration: Double, sampleInterval: Double?, maximumSamples: Int) throws -> [HoverChange] {
        guard duration > 0.35 else { return [] }
        let interval = max(sampleInterval ?? max(0.22, duration / Double(maximumSamples)), 0.12)
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 192, height: 108)
        generator.requestedTimeToleranceBefore = CMTime(seconds: min(0.08, interval / 3), preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: min(0.08, interval / 3), preferredTimescale: 600)

        var output: [HoverChange] = []
        var previous: PixelFrame?
        var time = 0.0
        var lastEmittedTime = -1.0
        while time <= duration {
            autoreleasepool {
                if let image = try? generator.copyCGImage(at: CMTime(seconds: min(time, max(0, duration - 0.03)), preferredTimescale: 600), actualTime: nil),
                   let frame = PixelFrame(image: image) {
                    if let previous,
                       let change = diff(previous, frame, time: time),
                       time - lastEmittedTime > 0.45 {
                        output.append(change)
                        lastEmittedTime = time
                    }
                    selfStorePrevious(frame, into: &previous)
                }
            }
            time += interval
        }
        return output
    }

    private static func selfStorePrevious(_ frame: PixelFrame, into previous: inout PixelFrame?) {
        previous = frame
    }

    private static func diff(_ lhs: PixelFrame, _ rhs: PixelFrame, time: Double) -> HoverChange? {
        guard lhs.width == rhs.width, lhs.height == rhs.height else { return nil }
        let total = lhs.width * lhs.height
        var count = 0
        var minX = lhs.width
        var minY = lhs.height
        var maxX = 0
        var maxY = 0
        for y in 0..<lhs.height {
            let row = y * lhs.width * 4
            for x in 0..<lhs.width {
                let offset = row + x * 4
                let delta = abs(Int(lhs.bytes[offset]) - Int(rhs.bytes[offset])) +
                    abs(Int(lhs.bytes[offset + 1]) - Int(rhs.bytes[offset + 1])) +
                    abs(Int(lhs.bytes[offset + 2]) - Int(rhs.bytes[offset + 2]))
                if delta > 76 {
                    count += 1
                    minX = min(minX, x)
                    minY = min(minY, y)
                    maxX = max(maxX, x)
                    maxY = max(maxY, y)
                }
            }
        }
        let fraction = Double(count) / Double(total)
        let normalizedWidth = Double(max(1, maxX - minX + 1)) / Double(lhs.width)
        let normalizedHeight = Double(max(1, maxY - minY + 1)) / Double(lhs.height)
        guard count >= 18,
              fraction > 0.0012,
              fraction < 0.34,
              normalizedWidth < 0.72,
              normalizedHeight < 0.48 else { return nil }
        let centerX = Double((minX + maxX) / 2) / Double(max(1, lhs.width - 1))
        let centerY = Double((minY + maxY) / 2) / Double(max(1, lhs.height - 1))
        return HoverChange(
            time: time,
            x: max(0, min(1, centerX.isFinite ? centerX : 0.5)),
            y: max(0, min(1, centerY.isFinite ? centerY : 0.5)),
            width: normalizedWidth,
            height: normalizedHeight,
            score: fraction
        )
    }

    private struct PixelFrame {
        var width: Int
        var height: Int
        var bytes: [UInt8]

        init?(image: CGImage) {
            width = image.width
            height = image.height
            guard width > 4, height > 4 else { return nil }
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                      data: &bytes,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}
