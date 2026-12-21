import AVFoundation

extension AVAssetImageGenerator {
    /// Awaited form of the modern macOS image-generation API. Centralizing the
    /// continuation keeps media scanners/thumbnail loaders off the deprecated
    /// synchronous copy API without changing their deterministic serial order.
    func cgImage(at time: CMTime) async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            generateCGImageAsynchronously(for: time) { image, _, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? StudioError.exportFailed("Video frame generation failed."))
                }
            }
        }
    }
}
