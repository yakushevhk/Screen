import AVFoundation

enum WaveformAnalyzer {
    static func analyze(url: URL, bucketCount: Int = 320) async throws -> [Float] {
        try await Task.detached(priority: .userInitiated) {
            try await analyzeSynchronously(url: url, bucketCount: bucketCount)
        }.value
    }

    private static func analyzeSynchronously(url: URL, bucketCount: Int) async throws -> [Float] {
        let asset = AVURLAsset(url: url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = audioTracks.first else { return [] }
        let duration = max(0.05, try await asset.load(.duration).seconds)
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
        var channels = 2
        let formatDescriptions = try await track.load(.formatDescriptions)
        if let rawDescription = formatDescriptions.first,
           let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(rawDescription as! CMFormatDescription) {
            sampleRate = streamDescription.pointee.mSampleRate
            channels = max(1, Int(streamDescription.pointee.mChannelsPerFrame))
        }

        var buckets = [Float](repeating: 0, count: bucketCount)
        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var byteCount = 0
            var dataPointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &byteCount, dataPointerOut: &dataPointer) == noErr,
                  let dataPointer,
                  byteCount > 0 else { continue }
            let frameCount = byteCount / (MemoryLayout<Float>.size * channels)
            guard frameCount > 0 else { continue }
            let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            dataPointer.withMemoryRebound(to: Float.self, capacity: frameCount * channels) { samples in
                for frame in 0..<frameCount {
                    var amplitude: Float = 0
                    for channel in 0..<channels {
                        amplitude = max(amplitude, abs(samples[frame * channels + channel]))
                    }
                    let time = presentation + Double(frame) / sampleRate
                    let bucket = min(bucketCount - 1, max(0, Int((time / duration) * Double(bucketCount))))
                    buckets[bucket] = max(buckets[bucket], min(1, amplitude))
                }
            }
        }
        if reader.status == .failed {
            throw reader.error ?? StudioError.exportFailed("Audio waveform analysis failed.")
        }
        normalizeSilencedBuckets(&buckets)
        return buckets
    }

    private static func normalizeSilencedBuckets(_ buckets: inout [Float]) {
        guard let maximum = buckets.max(), maximum > 0 else { return }
        for index in buckets.indices {
            buckets[index] = max(0.03, buckets[index] / maximum)
        }
    }
}
