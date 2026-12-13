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
    var fillRatio: Double = 0
    var controlLike: Bool = false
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

    private struct DiffComponent {
        var count = 0
        var minX = Int.max
        var minY = Int.max
        var maxX = 0
        var maxY = 0

        var width: Int { max(1, maxX - minX + 1) }
        var height: Int { max(1, maxY - minY + 1) }
        var fillRatio: Double { Double(count) / Double(width * height) }
        var aspectRatio: Double { Double(width) / Double(height) }

        mutating func add(x: Int, y: Int) {
            count += 1
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }
    }

    /// Finds localized, control-shaped pixel changes instead of treating every changed
    /// pixel in the frame as one giant rectangle. Hover effects are normally compact
    /// filled UI-state changes (a button tint, menu item highlight or focus ring), while
    /// scrolling/video motion creates either very large or very sparse components. The
    /// analyzer still falls back to the global bounding box for compatibility, but the
    /// control-shaped candidate carries confidence metadata consumed by auto-zoom.
    private static func diff(_ lhs: PixelFrame, _ rhs: PixelFrame, time: Double) -> HoverChange? {
        guard lhs.width == rhs.width, lhs.height == rhs.height else { return nil }
        let total = lhs.width * lhs.height
        var mask = [Bool](repeating: false, count: total)
        var count = 0
        var globalMinX = lhs.width
        var globalMinY = lhs.height
        var globalMaxX = 0
        var globalMaxY = 0
        for y in 0..<lhs.height {
            let row = y * lhs.width * 4
            for x in 0..<lhs.width {
                let offset = row + x * 4
                let delta = abs(Int(lhs.bytes[offset]) - Int(rhs.bytes[offset])) +
                    abs(Int(lhs.bytes[offset + 1]) - Int(rhs.bytes[offset + 1])) +
                    abs(Int(lhs.bytes[offset + 2]) - Int(rhs.bytes[offset + 2]))
                if delta > 76 {
                    let index = y * lhs.width + x
                    mask[index] = true
                    count += 1
                    globalMinX = min(globalMinX, x)
                    globalMinY = min(globalMinY, y)
                    globalMaxX = max(globalMaxX, x)
                    globalMaxY = max(globalMaxY, y)
                }
            }
        }
        let fraction = Double(count) / Double(total)
        guard count >= 18,
              fraction > 0.0012,
              fraction < 0.34 else { return nil }

        var visited = [Bool](repeating: false, count: total)
        var components: [DiffComponent] = []
        for start in 0..<total where mask[start] && !visited[start] {
            var component = DiffComponent()
            var stack = [start]
            visited[start] = true
            while let index = stack.popLast() {
                let x = index % lhs.width
                let y = index / lhs.width
                component.add(x: x, y: y)
                for dy in -1...1 {
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let nx = x + dx
                        let ny = y + dy
                        guard nx >= 0, ny >= 0, nx < lhs.width, ny < lhs.height else { continue }
                        let neighbor = ny * lhs.width + nx
                        if mask[neighbor] && !visited[neighbor] {
                            visited[neighbor] = true
                            stack.append(neighbor)
                        }
                    }
                }
            }
            if component.count >= 8 {
                components.append(component)
            }
        }

        func normalizedWidth(_ width: Int) -> Double { Double(width) / Double(lhs.width) }
        func normalizedHeight(_ height: Int) -> Double { Double(height) / Double(lhs.height) }
        func isControlLike(_ component: DiffComponent) -> Bool {
            let width = normalizedWidth(component.width)
            let height = normalizedHeight(component.height)
            return width >= 0.012 && width <= 0.68 &&
                height >= 0.01 && height <= 0.45 &&
                component.aspectRatio >= 0.18 && component.aspectRatio <= 9.5 &&
                component.fillRatio >= 0.045
        }

        let controlCandidates = components.filter(isControlLike)
        let bestControl = controlCandidates.max { lhsComponent, rhsComponent in
            Double(lhsComponent.count) * (0.5 + lhsComponent.fillRatio) < Double(rhsComponent.count) * (0.5 + rhsComponent.fillRatio)
        }
        let selected: DiffComponent
        let controlLike: Bool
        if let bestControl {
            selected = bestControl
            controlLike = true
        } else {
            guard globalMinX <= globalMaxX, globalMinY <= globalMaxY else { return nil }
            var fallback = DiffComponent(count: count, minX: globalMinX, minY: globalMinY, maxX: globalMaxX, maxY: globalMaxY)
            if fallback.width > 1 && fallback.height > 1 {
                // A full-frame/global diff fallback is intentionally lower confidence. Keep it
                // only when it satisfies the historical compact-region constraints.
                fallback.count = count
            }
            selected = fallback
            controlLike = false
        }

        let normalizedWidthValue = normalizedWidth(selected.width)
        let normalizedHeightValue = normalizedHeight(selected.height)
        guard normalizedWidthValue < 0.72,
              normalizedHeightValue < 0.48 else { return nil }
        let centerX = Double((selected.minX + selected.maxX) / 2) / Double(max(1, lhs.width - 1))
        let centerY = Double((selected.minY + selected.maxY) / 2) / Double(max(1, lhs.height - 1))
        let selectedFraction = Double(selected.count) / Double(total)
        return HoverChange(
            time: time,
            x: max(0, min(1, centerX.isFinite ? centerX : 0.5)),
            y: max(0, min(1, centerY.isFinite ? centerY : 0.5)),
            width: normalizedWidthValue,
            height: normalizedHeightValue,
            score: controlLike ? selectedFraction * (1 + selected.fillRatio) : selectedFraction * 0.45,
            fillRatio: selected.fillRatio,
            controlLike: controlLike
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
