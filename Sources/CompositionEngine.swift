import Foundation
import AVFoundation

struct StudioComposition {
    var asset: AVMutableComposition
    var videoComposition: AVMutableVideoComposition
    var audioMix: AVMutableAudioMix?
    var duration: Double
    var outputSize: CGSize
    var naturalVideoSize: CGSize
    var videoRect: CGRect
    var screenTrackID: CMPersistentTrackID
    var cameraTrackID: CMPersistentTrackID?
}

enum CompositionEngine {
    static func compose(document: ProjectDocument) async throws -> StudioComposition {
        let clips = try await normalizedClips(document.clips)
        guard !clips.isEmpty else { throw StudioError.invalidProject("The project has no video clips.") }

        let composition = AVMutableComposition()
        guard let screenTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw StudioError.exportFailed("Could not create the screen composition track.")
        }
        var cameraTrack: AVMutableCompositionTrack?
        var audioTracks: [CMPersistentTrackID: AVMutableCompositionTrack] = [:]
        var naturalSize = CGSize(width: 1280, height: 720)
        var foundNaturalSize = false

        var audioMixParameters: [AVMutableAudioMixInputParameters] = []
        var clipAudioParameters: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        var insertion = 0.0
        for clip in clips {
            let url = URL(fileURLWithPath: clip.mediaPath)
            guard FileManager.default.fileExists(atPath: clip.mediaPath) else {
                throw StudioError.invalidProject("Missing media file: \(clip.mediaPath)")
            }
            let asset = AVURLAsset(url: url)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let sourceScreenTrack = videoTracks.first else { throw StudioError.noVideoTrack }

            if !foundNaturalSize {
                let size = try await sourceScreenTrack.load(.naturalSize)
                naturalSize = CGSize(width: abs(size.width), height: abs(size.height))
                foundNaturalSize = true
            }

            let playbackDuration = max(0.05, clip.playbackDuration)
            try insertScaled(
                sourceTrack: sourceScreenTrack,
                into: screenTrack,
                sourceStart: clip.sourceStart,
                sourceEnd: clip.sourceEnd,
                insertion: insertion,
                playbackDuration: playbackDuration
            )

            if videoTracks.count > 1 {
                if cameraTrack == nil {
                    cameraTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                if let cameraTrack {
                    let cameraDelay = max(-0.75, min(0.75, document.settings.cameraDelay))
                    try? insertScaled(
                        sourceTrack: videoTracks[1],
                        into: cameraTrack,
                        sourceStart: clip.sourceStart + max(0, cameraDelay),
                        sourceEnd: clip.sourceEnd,
                        insertion: max(0, insertion + max(0, -cameraDelay)),
                        playbackDuration: playbackDuration
                    )
                }
            }

            for sourceAudioTrack in try await asset.loadTracks(withMediaType: .audio) {
                let key = sourceAudioTrack.trackID
                if audioTracks[key] == nil {
                    audioTracks[key] = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                }
                if let destination = audioTracks[key] {
                    try? insertScaled(
                        sourceTrack: sourceAudioTrack,
                        into: destination,
                        sourceStart: clip.sourceStart,
                        sourceEnd: clip.sourceEnd,
                        insertion: insertion,
                        playbackDuration: playbackDuration
                    )
                    let parameters: AVMutableAudioMixInputParameters
                    if let existing = clipAudioParameters[key] {
                        parameters = existing
                    } else {
                        let created = AVMutableAudioMixInputParameters(track: destination)
                        clipAudioParameters[key] = created
                        audioMixParameters.append(created)
                        parameters = created
                    }
                    applyClipVolume(parameters: parameters, clip: clip, insertion: insertion, playbackDuration: playbackDuration)
                }
            }
            insertion += playbackDuration
        }

        // Ducking is planned once per composition rather than inside the music
        // loop. Voiceover segments are direct narration ranges; transcript timing
        // and adaptive microphone-track analysis provide narration evidence for
        // the screen recording itself.
        let narrationRanges = document.settings.audioDuckingEnabled ? await narrationIntervals(document: document, clips: clips) : []

        for segment in document.audioSegments {
            guard FileManager.default.fileExists(atPath: segment.mediaPath) else { continue }
            let asset = AVURLAsset(url: URL(fileURLWithPath: segment.mediaPath))
            guard let sourceAudioTrack = try await asset.loadTracks(withMediaType: .audio).first,
                  let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let duration = max(0.05, (segment.sourceEnd - segment.sourceStart) / max(0.1, segment.speed))
            try? insertScaled(
                sourceTrack: sourceAudioTrack,
                into: destination,
                sourceStart: segment.sourceStart,
                sourceEnd: segment.sourceEnd,
                insertion: max(0, segment.insertAt),
                playbackDuration: duration
            )
            let parameters = AVMutableAudioMixInputParameters(track: destination)
            applyAudioSegmentVolume(
                parameters: parameters,
                segment: segment,
                playbackDuration: duration,
                narrationRanges: narrationRanges,
                settings: document.settings
            )
            audioMixParameters.append(parameters)
        }

        if document.settings.clickSoundsEnabled, !document.interactionEvents.isEmpty {
            let playbackClickEvents = document.interactionEvents.compactMap { event -> InteractionEvent? in
                guard (event.type == .click || event.type == .mouseDown),
                      let playbackTime = TimelineMapper.playbackTime(forSourceTime: event.time, in: document.clips) else { return nil }
                var copy = event
                copy.time = playbackTime
                return copy
            }.sorted { $0.time < $1.time }
            let clickVolume = max(0, min(2, document.settings.clickSoundVolume))
            if !document.settings.clickSoundCustomPath.isEmpty,
               FileManager.default.fileExists(atPath: document.settings.clickSoundCustomPath) {
                try? await insertCustomClickSamples(
                    events: playbackClickEvents,
                    samplePath: document.settings.clickSoundCustomPath,
                    duration: insertion,
                    volume: clickVolume,
                    composition: composition,
                    audioMixParameters: &audioMixParameters
                )
            } else {
                let clickURL = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-clicks-\(UUID().uuidString).wav")
                try? ClickSoundSynth.write(events: playbackClickEvents, duration: insertion, to: clickURL, style: document.settings.clickSoundStyle)
                if FileManager.default.fileExists(atPath: clickURL.path) {
                    let clickAsset = AVURLAsset(url: clickURL)
                    if let sourceClickTrack = try await clickAsset.loadTracks(withMediaType: .audio).first,
                       let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                        try? insertScaled(
                            sourceTrack: sourceClickTrack,
                            into: destination,
                            sourceStart: 0,
                            sourceEnd: insertion,
                            insertion: 0,
                            playbackDuration: insertion
                        )
                        let parameters = AVMutableAudioMixInputParameters(track: destination)
                        parameters.setVolume(Float(clickVolume), at: .zero)
                        audioMixParameters.append(parameters)
                    }
                }
            }
        }

        let duration = max(insertion, TimelineMapper.duration(for: clips))
        let outputSize = makeOutputSize(naturalVideoSize: naturalSize, settings: document.settings)
        let videoRect = makeVideoRect(outputSize: outputSize, naturalVideoSize: naturalSize, settings: document.settings)
        let videoComposition = makeVideoComposition(
            duration: duration,
            outputSize: outputSize,
            videoRect: videoRect,
            naturalVideoSize: naturalSize,
            screenTrack: screenTrack,
            cameraTrack: cameraTrack,
            document: document
        )
        let audioMix: AVMutableAudioMix?
        if audioMixParameters.isEmpty {
            audioMix = nil
        } else {
            let mix = AVMutableAudioMix()
            mix.inputParameters = audioMixParameters
            audioMix = mix
        }

        return StudioComposition(
            asset: composition,
            videoComposition: videoComposition,
            audioMix: audioMix,
            duration: duration,
            outputSize: outputSize,
            naturalVideoSize: naturalSize,
            videoRect: videoRect,
            screenTrackID: screenTrack.trackID,
            cameraTrackID: cameraTrack?.trackID
        )
    }

    private static func insertCustomClickSamples(
        events: [InteractionEvent],
        samplePath: String,
        duration: Double,
        volume: Double,
        composition: AVMutableComposition,
        audioMixParameters: inout [AVMutableAudioMixInputParameters]
    ) async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: samplePath))
        guard let sourceTrack = try await asset.loadTracks(withMediaType: .audio).first else { return }
        let assetDuration = try await asset.load(.duration).seconds
        guard assetDuration.isFinite, assetDuration > 0.01 else { return }
        let sampleDuration = min(max(0.01, assetDuration), 2.0)
        var lanes: [(track: AVMutableCompositionTrack, end: Double)] = []

        for event in events where event.time >= 0 && event.time < duration {
            let audibleDuration = min(sampleDuration, duration - event.time)
            guard audibleDuration > 0.01 else { continue }
            var laneIndex = lanes.firstIndex(where: { $0.end <= event.time + 0.004 })
            if laneIndex == nil {
                guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                let parameters = AVMutableAudioMixInputParameters(track: track)
                parameters.setVolume(Float(volume), at: .zero)
                audioMixParameters.append(parameters)
                lanes.append((track, 0))
                laneIndex = lanes.indices.last
            }
            guard let index = laneIndex else { continue }
            let timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: audibleDuration, preferredTimescale: 600))
            do {
                try lanes[index].track.insertTimeRange(timeRange, of: sourceTrack, at: CMTime(seconds: event.time, preferredTimescale: 600))
                lanes[index].end = event.time + audibleDuration
            } catch {
                // Overlapping or unsupported sample insertion should not make the whole export fail;
                // the original recording audio remains authoritative.
                continue
            }
        }
    }

    static func normalizedClips(_ clips: [TimelineClip]) async throws -> [TimelineClip] {
        var result: [TimelineClip] = []
        for original in clips {
            var clip = original
            clip.speed = max(0.1, min(8, clip.speed))
            if clip.sourceEnd <= clip.sourceStart || clip.sourceEnd == 0 {
                let asset = AVURLAsset(url: URL(fileURLWithPath: clip.mediaPath))
                let duration = try await asset.load(.duration).seconds
                if duration.isFinite && duration > 0 {
                    clip.sourceEnd = duration
                }
            }
            clip.sourceStart = max(0, clip.sourceStart)
            clip.sourceEnd = max(clip.sourceStart + 0.05, clip.sourceEnd)
            result.append(clip)
        }
        return result
    }

    private struct DuckEnvelope {
        var attackStart: Double
        var duckStart: Double
        var releaseStart: Double
        var releaseEnd: Double
    }

    /// Returns playback-time narration ranges. Explicit voiceover clips are
    /// always narration. Transcript timing and mono-microphone voice activity cover
    /// narration recorded with the screen itself; when neither exists
    /// the feature still works non-destructively for added voiceovers.
    private static func narrationIntervals(document: ProjectDocument, clips: [TimelineClip]) async -> [(start: Double, end: Double)] {
        var ranges: [(start: Double, end: Double)] = []
        var sourceNarrationByPath: [String: [(start: Double, end: Double)]] = [:]

        // Prefer true microphone-like source tracks when available. OpenStudio
        // records microphone audio as a mono 44.1 kHz track separate from stereo
        // system audio, so channel count is a useful, dependency-free discriminator.
        // Imported single-mono-track videos are also treated as narration because
        // that is normally exactly what a talking-head/product-demo source is.
        for mediaPath in Set(clips.map(\.mediaPath)) {
            guard FileManager.default.fileExists(atPath: mediaPath) else { continue }
            let asset = AVURLAsset(url: URL(fileURLWithPath: mediaPath))
            guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio), !audioTracks.isEmpty else { continue }
            for track in audioTracks {
                let channels = NarrationActivityAnalyzer.channelCount(for: track)
                let microphoneLike = channels == 1 || (audioTracks.count == 1 && document.settings.microphoneEnabled && !document.settings.systemAudioEnabled)
                guard microphoneLike else { continue }
                let detected = await NarrationActivityAnalyzer.activeIntervals(url: URL(fileURLWithPath: mediaPath), trackID: track.trackID)
                sourceNarrationByPath[mediaPath, default: []] += detected
            }
        }

        for clip in clips where !clip.muted && clip.volume > 0.01 {
            for sourceRange in sourceNarrationByPath[clip.mediaPath] ?? [] {
                let sourceStart = max(clip.sourceStart, sourceRange.start)
                let sourceEnd = min(clip.sourceEnd, sourceRange.end)
                guard sourceEnd > sourceStart,
                      let start = TimelineMapper.playbackTime(forSourceTime: sourceStart, clipID: clip.id, in: clips),
                      let end = TimelineMapper.playbackTime(forSourceTime: sourceEnd, clipID: clip.id, in: clips),
                      end > start else { continue }
                ranges.append((start, end))
            }
        }

        for segment in document.audioSegments where segment.kind == .voiceover {
            let duration = max(0, (segment.sourceEnd - segment.sourceStart) / max(0.1, segment.speed))
            guard duration > 0.02 else { continue }
            let start = max(0, segment.insertAt)
            ranges.append((start, start + duration))
        }
        // Caption overlays alone are deliberately not narration evidence: users
        // can add manual labels/title-like captions that do not represent speech.
        // When captions were generated from a transcript, the source transcript
        // below supplies the timing without that false-positive class.
        if !document.transcript.isEmpty {
            for caption in CaptionEngine.playbackCaptions(from: document.transcript, clips: clips) where caption.end > caption.start {
                ranges.append((max(0, caption.start), caption.end))
            }
        }
        return mergeIntervals(ranges, joinGap: 0.18)
    }

    private static func mergeIntervals(_ ranges: [(start: Double, end: Double)], joinGap: Double) -> [(start: Double, end: Double)] {
        let sorted = ranges
            .filter { $0.end - $0.start > 0.01 }
            .sorted { $0.start < $1.start }
        var output: [(start: Double, end: Double)] = []
        for range in sorted {
            if let last = output.last, range.start <= last.end + joinGap {
                output[output.count - 1].end = max(last.end, range.end)
            } else {
                output.append(range)
            }
        }
        return output
    }

    private static func makeDuckEnvelopes(narrationRanges: [(start: Double, end: Double)], settings: ProjectSettings) -> [DuckEnvelope] {
        let attack = max(0, min(1.5, settings.audioDuckingAttack))
        let release = max(0, min(2.5, settings.audioDuckingRelease))
        let hold = max(0, min(1.5, settings.audioDuckingHold))
        var envelopes: [DuckEnvelope] = []
        for range in mergeIntervals(narrationRanges, joinGap: 0.05) {
            var envelope = DuckEnvelope(
                attackStart: range.start - attack,
                duckStart: range.start,
                releaseStart: range.end + hold,
                releaseEnd: range.end + hold + release
            )
            // If the release of one narration phrase overlaps the attack of the
            // next, keep music down between them. This avoids the audible pumping
            // that makes simplistic duckers feel amateur.
            if let last = envelopes.last, envelope.attackStart <= last.releaseEnd {
                var merged = last
                merged.duckStart = min(merged.duckStart, envelope.duckStart)
                merged.releaseStart = max(merged.releaseStart, envelope.releaseStart)
                merged.releaseEnd = max(merged.releaseEnd, envelope.releaseEnd)
                envelopes[envelopes.count - 1] = merged
            } else {
                envelopes.append(envelope)
            }
        }
        return envelopes
    }

    private static func duckingGain(at time: Double, envelopes: [DuckEnvelope], level: Double) -> Double {
        guard !envelopes.isEmpty else { return 1 }
        let duckLevel = max(0, min(1, level))
        var influence = 0.0
        for envelope in envelopes {
            guard time >= envelope.attackStart, time <= envelope.releaseEnd else { continue }
            let value: Double
            if time < envelope.duckStart {
                let attack = max(0.001, envelope.duckStart - envelope.attackStart)
                value = max(0, min(1, (time - envelope.attackStart) / attack))
            } else if time <= envelope.releaseStart {
                value = 1
            } else {
                let release = max(0.001, envelope.releaseEnd - envelope.releaseStart)
                value = max(0, min(1, 1 - (time - envelope.releaseStart) / release))
            }
            influence = max(influence, value)
        }
        return 1 - influence * (1 - duckLevel)
    }

    private static func manualAutomationGain(at time: Double, segmentStart: Double, keyframes: [VolumeKeyframe]) -> Double {
        let sorted = keyframes
            .filter { $0.time.isFinite && $0.volume.isFinite }
            .sorted { $0.time < $1.time }
        guard let first = sorted.first, let last = sorted.last else { return 1 }
        func clampedVolume(_ value: Double) -> Double { max(0, min(2, value)) }
        let local = time - segmentStart
        if local <= first.time { return clampedVolume(first.volume) }
        if local >= last.time { return clampedVolume(last.volume) }
        for index in 0..<(sorted.count - 1) {
            let left = sorted[index]
            let right = sorted[index + 1]
            guard local >= left.time, local <= right.time else { continue }
            let span = max(0.001, right.time - left.time)
            let progress = (local - left.time) / span
            return clampedVolume(left.volume + (right.volume - left.volume) * progress)
        }
        return 1
    }

    /// Applies base gain, user-authored volume keyframes and automatic music
    /// ducking as one coherent gain curve. Keyframes are multiplicative so the
    /// normal Volume slider remains a trim control above the automation curve.
    private static func applyAudioSegmentVolume(
        parameters: AVMutableAudioMixInputParameters,
        segment: AudioSegment,
        playbackDuration: Double,
        narrationRanges: [(start: Double, end: Double)],
        settings: ProjectSettings
    ) {
        let baseVolume = max(0, min(2, segment.volume))
        guard playbackDuration > 0.01 else {
            parameters.setVolume(Float(baseVolume), at: .zero)
            return
        }
        let segmentStart = max(0, segment.insertAt)
        let segmentEnd = segmentStart + playbackDuration
        let keyframes = segment.volumeKeyframes
            .filter { $0.time.isFinite && $0.volume.isFinite }
            .sorted { $0.time < $1.time }
        let envelopes = settings.audioDuckingEnabled && segment.kind == .music
            ? makeDuckEnvelopes(narrationRanges: narrationRanges, settings: settings)
            : []

        guard !keyframes.isEmpty || !envelopes.isEmpty else {
            parameters.setVolume(Float(baseVolume), at: .zero)
            return
        }

        func totalGain(at time: Double) -> Double {
            baseVolume
                * manualAutomationGain(at: time, segmentStart: segmentStart, keyframes: keyframes)
                * duckingGain(at: time, envelopes: envelopes, level: settings.audioDuckingLevel)
        }

        var points: [Double] = [segmentStart, segmentEnd]
        for keyframe in keyframes {
            points.append(max(segmentStart, min(segmentEnd, segmentStart + keyframe.time)))
        }
        for envelope in envelopes {
            for point in [envelope.attackStart, envelope.duckStart, envelope.releaseStart, envelope.releaseEnd] {
                if point > segmentStart, point < segmentEnd { points.append(point) }
            }
        }
        // Manual automation and ducking are both piecewise-linear; their product
        // is not. When both systems affect the same music bed, sample the combined
        // curve at 50 ms intervals. This is dense enough for smooth commercial-style
        // gain riding while avoiding thousands of ramps for ordinary projects.
        if !keyframes.isEmpty, !envelopes.isEmpty {
            var sample = segmentStart + 0.05
            while sample < segmentEnd {
                points.append(sample)
                sample += 0.05
            }
        }
        points.sort()
        var uniquePoints: [Double] = []
        for point in points where point.isFinite {
            if uniquePoints.last.map({ abs($0 - point) > 0.004 }) ?? true {
                uniquePoints.append(point)
            }
        }
        guard uniquePoints.count > 1 else {
            parameters.setVolume(Float(totalGain(at: segmentStart)), at: CMTime(seconds: segmentStart, preferredTimescale: 600))
            return
        }

        parameters.setVolume(Float(totalGain(at: uniquePoints[0])), at: CMTime(seconds: uniquePoints[0], preferredTimescale: 600))
        for index in 0..<(uniquePoints.count - 1) {
            let start = uniquePoints[index]
            let end = uniquePoints[index + 1]
            guard end - start > 0.008 else { continue }
            parameters.setVolumeRamp(
                fromStartVolume: Float(totalGain(at: start)),
                toEndVolume: Float(totalGain(at: end)),
                timeRange: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
            )
        }
    }

    private static func applyClipVolume(parameters: AVMutableAudioMixInputParameters, clip: TimelineClip, insertion: Double, playbackDuration: Double) {
        let volume = Float(clip.muted ? 0 : max(0, min(2, clip.volume)))
        let start = CMTime(seconds: max(0, insertion), preferredTimescale: 600)
        let end = CMTime(seconds: max(0, insertion + playbackDuration), preferredTimescale: 600)
        let fadeIn = min(max(0, clip.fadeIn), playbackDuration)
        let fadeOut = min(max(0, clip.fadeOut), playbackDuration)
        if fadeIn > 0.01 {
            parameters.setVolume(0, at: start)
            parameters.setVolumeRamp(fromStartVolume: 0, toEndVolume: volume, timeRange: CMTimeRange(start: start, duration: CMTime(seconds: fadeIn, preferredTimescale: 600)))
        } else {
            parameters.setVolume(volume, at: start)
        }
        if fadeOut > 0.01, playbackDuration > fadeIn + 0.01 {
            let fadeStart = CMTime(seconds: max(insertion, insertion + playbackDuration - fadeOut), preferredTimescale: 600)
            parameters.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0, timeRange: CMTimeRange(start: fadeStart, end: end))
        }
    }

    private static func insertScaled(
        sourceTrack: AVAssetTrack,
        into destination: AVMutableCompositionTrack,
        sourceStart: Double,
        sourceEnd: Double,
        insertion: Double,
        playbackDuration: Double
    ) throws {
        let sourceDuration = max(0.05, sourceEnd - sourceStart)
        let sourceRange = CMTimeRange(
            start: CMTime(seconds: sourceStart, preferredTimescale: 600),
            duration: CMTime(seconds: sourceDuration, preferredTimescale: 600)
        )
        let insertionTime = CMTime(seconds: insertion, preferredTimescale: 600)
        try destination.insertTimeRange(sourceRange, of: sourceTrack, at: insertionTime)
        let insertedRange = CMTimeRange(start: insertionTime, duration: sourceRange.duration)
        let scaledDuration = CMTime(seconds: playbackDuration, preferredTimescale: 600)
        if abs(scaledDuration.seconds - sourceRange.duration.seconds) > 0.001 {
            destination.scaleTimeRange(insertedRange, toDuration: scaledDuration)
        }
    }

    static func makeOutputSize(naturalVideoSize: CGSize, settings: ProjectSettings) -> CGSize {
        let naturalOutputWidth = max(2, Double(naturalVideoSize.width + CGFloat(settings.padding * 2)))
        let naturalOutputHeight = max(2, Double(naturalVideoSize.height + CGFloat(settings.padding * 2)))

        // Explicit legacy/custom dimensions are an intentional override.
        if settings.exportWidth > 0 || settings.exportHeight > 0 {
            var width = settings.exportWidth > 0 ? settings.exportWidth : naturalOutputWidth
            var height = settings.exportHeight > 0 ? settings.exportHeight : naturalOutputHeight
            if settings.exportWidth > 0 && settings.exportHeight == 0 {
                height = naturalOutputHeight * (width / naturalOutputWidth)
            } else if settings.exportHeight > 0 && settings.exportWidth == 0 {
                width = naturalOutputWidth * (height / naturalOutputHeight)
            }
            return CGSize(width: even(CGFloat(width)), height: even(CGFloat(height)))
        }

        var aspect = naturalOutputWidth / naturalOutputHeight
        switch settings.exportAspectRatio.lowercased() {
        case "16:9", "wide": aspect = 16.0 / 9.0
        case "4:3": aspect = 4.0 / 3.0
        case "1:1", "square": aspect = 1
        case "4:5": aspect = 4.0 / 5.0
        case "9:16", "vertical": aspect = 9.0 / 16.0
        default: break
        }

        // Preserve approximately the source canvas area when only the aspect changes.
        let area = naturalOutputWidth * naturalOutputHeight
        var width = sqrt(area * aspect)
        var height = width / aspect

        let resolutionTarget: Double?
        switch settings.exportResolution.lowercased() {
        case "720p", "720": resolutionTarget = 720
        case "1080p", "1080": resolutionTarget = 1080
        case "1440p", "1440": resolutionTarget = 1440
        case "4k", "2160p", "2160": resolutionTarget = 2160
        default: resolutionTarget = nil
        }
        if let resolutionTarget {
            if aspect >= 1 {
                height = resolutionTarget
                width = height * aspect
            } else {
                width = resolutionTarget
                height = width / aspect
            }
        }
        return CGSize(width: even(CGFloat(width)), height: even(CGFloat(height)))
    }

    private static func makeVideoRect(outputSize: CGSize, naturalVideoSize: CGSize, settings: ProjectSettings) -> CGRect {
        let padding = CGFloat(settings.padding)
        let available = CGSize(width: max(2, outputSize.width - padding * 2), height: max(2, outputSize.height - padding * 2))
        // Social-vertical exports use the full safe viewport as the visible crop. The renderer
        // then pans the landscape source inside that viewport instead of letterboxing it into a
        // tiny horizontal strip.
        if settings.exportSmartVerticalReframe,
           outputSize.height > outputSize.width,
           naturalVideoSize.width > naturalVideoSize.height {
            return CGRect(x: padding, y: padding, width: available.width, height: available.height).integral
        }
        let scale = min(available.width / max(1, naturalVideoSize.width), available.height / max(1, naturalVideoSize.height))
        let size = CGSize(width: floor(naturalVideoSize.width * scale), height: floor(naturalVideoSize.height * scale))
        return CGRect(x: (outputSize.width - size.width) / 2, y: (outputSize.height - size.height) / 2, width: size.width, height: size.height).integral
    }

    private static func makeVideoComposition(
        duration: Double,
        outputSize: CGSize,
        videoRect: CGRect,
        naturalVideoSize: CGSize,
        screenTrack: AVMutableCompositionTrack,
        cameraTrack: AVMutableCompositionTrack?,
        document: ProjectDocument
    ) -> AVMutableVideoComposition {
        configureStudioRenderModel(StudioRenderModel(
            outputSize: outputSize,
            duration: duration,
            videoRect: videoRect,
            naturalVideoSize: naturalVideoSize,
            screenTrackID: screenTrack.trackID,
            cameraTrackID: cameraTrack?.trackID,
            zooms: document.zooms,
            cameraLayouts: document.cameraLayouts,
            masks: document.masks,
            captions: document.captions,
            titleCards: document.titleCards,
            annotations: document.annotations,
            shortcuts: document.shortcuts,
            cursorSegments: document.cursorSegments,
            interactionEvents: document.interactionEvents,
            clips: document.clips,
            settings: document.settings
        ))

        let composition = AVMutableVideoComposition()
        composition.customVideoCompositorClass = StudioVideoCompositor.self
        composition.renderSize = outputSize
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(10, min(120, document.settings.exportFrameRate))))
        composition.renderScale = 1

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: max(0.05, duration), preferredTimescale: 600))
        var layerInstructions: [AVMutableVideoCompositionLayerInstruction] = [AVMutableVideoCompositionLayerInstruction(assetTrack: screenTrack)]
        if let cameraTrack {
            layerInstructions.append(AVMutableVideoCompositionLayerInstruction(assetTrack: cameraTrack))
        }
        instruction.layerInstructions = layerInstructions
        composition.instructions = [instruction]
        return composition
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        CGFloat(max(2, Int(value) & ~1))
    }
}
