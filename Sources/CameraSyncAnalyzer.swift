import AVFoundation
import Foundation

struct CameraSyncMeasurement: Codable, Hashable {
    var trackOffsetSeconds: Double
    var cameraFirstFrameSeconds: Double
    var audioFirstFrameSeconds: Double
    var method: String
}

enum CameraSyncAnalyzer {
    static func measureTrackOffset(url: URL) async throws -> CameraSyncMeasurement {
        try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            guard videoTracks.count > 1, let audioTrack = audioTracks.first else {
                throw StudioError.invalidProject("Camera sync measurement requires a recording with a camera video track and an audio track.")
            }
            guard let cameraTime = firstPresentationTime(asset: asset, track: videoTracks[1]),
                  let audioTime = firstPresentationTime(asset: asset, track: audioTrack) else {
                throw StudioError.invalidProject("Could not read camera/audio synchronization samples.")
            }
            if let audiovisual = measureAudiovisualTransient(url: url) {
                return CameraSyncMeasurement(
                    trackOffsetSeconds: audiovisual - audioTime + cameraTime,
                    cameraFirstFrameSeconds: cameraTime,
                    audioFirstFrameSeconds: audioTime,
                    method: "audiovisual-transient"
                )
            }
            return CameraSyncMeasurement(
                trackOffsetSeconds: cameraTime - audioTime,
                cameraFirstFrameSeconds: cameraTime,
                audioFirstFrameSeconds: audioTime,
                method: "track-start-offset"
            )
        }.value
    }

    private static func firstPresentationTime(asset: AVAsset, track: AVAssetTrack) -> Double? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading(), let sample = output.copyNextSampleBuffer() else { return nil }
        let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
        return seconds.isFinite ? seconds : nil
    }

    private static func measureAudiovisualTransient(url: URL) -> Double? {
        guard let audioPeak = detectAudioImpulse(url: url),
              let videoFlash = detectVideoFlash(url: url) else { return nil }
        return videoFlash - audioPeak
    }

    private static func ffmpegData(url: URL, arguments: [String]) -> Data? {
        guard let ffmpeg = MediaTools.ffmpegPath() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-hide_banner", "-loglevel", "error", "-i", url.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, !data.isEmpty else { return nil }
            return data
        } catch {
            return nil
        }
    }

    private static func detectAudioImpulse(url: URL) -> Double? {
        guard let data = ffmpegData(url: url, arguments: ["-map", "0:a:0", "-t", "12", "-f", "s16le", "-ac", "1", "-ar", "48000", "-"]) else { return nil }
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 4800 else { return nil }
        let samples = data.withUnsafeBytes { rawBuffer -> [Int16] in
            guard let base = rawBuffer.bindMemory(to: Int16.self).baseAddress else { return [] }
            return Array(UnsafeBufferPointer(start: base, count: sampleCount))
        }
        let window = 480
        var energies: [(time: Double, peak: Double)] = []
        energies.reserveCapacity(sampleCount / window)
        var index = 0
        while index + window <= sampleCount {
            var peak = 0.0
            for sample in samples[index..<index + window] {
                peak = max(peak, abs(Double(sample)))
            }
            energies.append((Double(index + window / 2) / 48000.0, peak))
            index += window
        }
        guard let loudest = energies.max(by: { $0.peak < $1.peak }) else { return nil }
        let sorted = energies.map(\.peak).sorted()
        let median = sorted[max(0, sorted.count / 2)]
        guard loudest.peak > 1200, loudest.peak > max(2400, median * 4.5) else { return nil }
        return loudest.time
    }

    private static func detectVideoFlash(url: URL) -> Double? {
        let fps = 30.0
        let width = 64
        let height = 64
        let bytesPerFrame = width * height
        guard let data = ffmpegData(url: url, arguments: ["-map", "0:v:1", "-t", "12", "-vf", "fps=30,scale=64:64", "-f", "rawvideo", "-pix_fmt", "gray", "-"]) else { return nil }
        let frameCount = data.count / bytesPerFrame
        guard frameCount > 20 else { return nil }
        var means = [Double]()
        means.reserveCapacity(frameCount)
        for frame in 0..<frameCount {
            let start = frame * bytesPerFrame
            var sum = 0
            for byte in data[start..<start + bytesPerFrame] { sum += Int(byte) }
            means.append(Double(sum) / Double(bytesPerFrame))
        }
        var deltas = [(time: Double, delta: Double)]()
        for index in 16..<frameCount {
            deltas.append((Double(index) / fps, means[index] - means[index - 1]))
        }
        guard let strongest = deltas.max(by: { $0.delta < $1.delta }) else { return nil }
        let sortedMagnitudes = deltas.map { abs($0.delta) }.sorted()
        let medianMagnitude = sortedMagnitudes[max(0, sortedMagnitudes.count / 2)]
        guard strongest.delta > 7, strongest.delta > max(12, medianMagnitude * 4) else { return nil }
        return strongest.time
    }
}
