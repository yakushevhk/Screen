import AVFoundation

/// Energy-based narration activity detector for source audio tracks.
///
/// A true speech model would be heavier and would make composition depend on a
/// model download. For a screen recorder the practical signal is simpler:
/// microphone tracks are normally mono and comparatively clean. We therefore
/// analyze mono microphone-like tracks with adaptive noise-floor energy
/// detection, then merge short speech gaps into stable narration phrases. The
/// result is only used to ride music gain; it never destructively edits audio.
enum NarrationActivityAnalyzer {
    private static let cacheLock = NSLock()
    private static var intervalCache: [String: [(start: Double, end: Double)]] = [:]

    static func activeIntervals(url: URL, trackID: CMPersistentTrackID) async -> [(start: Double, end: Double)] {
        let modification = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(trackID)|\(modification)"
        if let cached = cachedIntervals(for: key) { return cached }

        let intervals = (try? await Task.detached(priority: .utility) {
            try await analyzeSynchronously(url: url, trackID: trackID)
        }.value) ?? []

        storeIntervals(intervals, for: key)
        return intervals
    }

    private static func cachedIntervals(for key: String) -> [(start: Double, end: Double)]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return intervalCache[key]
    }

    private static func storeIntervals(_ intervals: [(start: Double, end: Double)], for key: String) {
        cacheLock.lock()
        intervalCache[key] = intervals
        cacheLock.unlock()
    }

    static func channelCount(for track: AVAssetTrack) async -> Int {
        let descriptions = (try? await track.load(.formatDescriptions)) ?? []
        guard let rawDescription = descriptions.first,
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(rawDescription as! CMFormatDescription) else { return 0 }
        return Int(streamDescription.pointee.mChannelsPerFrame)
    }

    private static func analyzeSynchronously(url: URL, trackID: CMPersistentTrackID) async throws -> [(start: Double, end: Double)] {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first(where: { $0.trackID == trackID }) else { return [] }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var sampleRate = 48_000.0
        var channels = max(1, await channelCount(for: track))
        let formatDescriptions = try await track.load(.formatDescriptions)
        if let rawDescription = formatDescriptions.first,
           let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(rawDescription as! CMFormatDescription) {
            sampleRate = streamDescription.pointee.mSampleRate
            channels = max(1, Int(streamDescription.pointee.mChannelsPerFrame))
        }

        let windowDuration = 0.1
        var windows: [(start: Double, end: Double, rms: Double)] = []
        var windowStart: Double?
        var squareSum = 0.0
        var frameCountInWindow = 0

        func flushWindow() {
            guard let start = windowStart, frameCountInWindow > 0 else { return }
            let rms = (squareSum / Double(frameCountInWindow)).squareRoot()
            windows.append((start, start + windowDuration, rms))
            squareSum = 0
            frameCountInWindow = 0
        }

        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var byteCount = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &byteCount, dataPointerOut: &dataPointer) == noErr,
                  let dataPointer,
                  byteCount > 0 else { continue }
            let frames = byteCount / (MemoryLayout<Float>.size * channels)
            guard frames > 0 else { continue }
            let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            dataPointer.withMemoryRebound(to: Float.self, capacity: frames * channels) { samples in
                for frame in 0..<frames {
                    let time = presentation + Double(frame) / sampleRate
                    let bucketStart = (time / windowDuration).rounded(.down) * windowDuration
                    if windowStart == nil { windowStart = bucketStart }
                    if let currentStart = windowStart, bucketStart > currentStart {
                        flushWindow()
                        windowStart = bucketStart
                    }
                    var channelSquares = 0.0
                    for channel in 0..<channels {
                        let value = Double(samples[frame * channels + channel])
                        channelSquares += value * value
                    }
                    squareSum += channelSquares / Double(channels)
                    frameCountInWindow += 1
                }
            }
        }
        flushWindow()
        if reader.status == .failed {
            throw reader.error ?? StudioError.exportFailed("Narration activity analysis failed.")
        }
        guard !windows.isEmpty else { return [] }

        let sortedLevels = windows.map(\.rms).sorted()
        let noiseIndex = min(sortedLevels.count - 1, max(0, Int(Double(sortedLevels.count - 1) * 0.2)))
        let noiseFloor = sortedLevels[noiseIndex]
        // Low-volume microphone noise should not hold music down forever, but
        // quiet speech must still trigger. A 3x adaptive floor with a deliberately
        // low absolute minimum catches quiet narration while still ignoring normal
        // microphone hiss on recordings that are mostly silent.
        let threshold = max(0.0015, noiseFloor * 3)
        let active = windows.filter { $0.rms >= threshold }
        guard !active.isEmpty else { return [] }

        var ranges: [(start: Double, end: Double)] = []
        for window in active {
            if let last = ranges.last, window.start <= last.end + 0.35 {
                ranges[ranges.count - 1].end = max(last.end, window.end)
            } else {
                ranges.append((max(0, window.start - 0.04), window.end + 0.04))
            }
        }
        return ranges.filter { $0.end - $0.start >= 0.18 }
    }
}
