import Foundation
import AVFoundation

/// File-backed asset cache shared by repeated preview rebuilds.
/// AVFoundation track loading is asynchronous and surprisingly expensive on
/// long multi-clip timelines. Keying by modification revision keeps overwritten
/// media safe while allowing unchanged sources to reuse AVAsset's loaded metadata.
private final class CompositionAssetCache: @unchecked Sendable {
    static let shared = CompositionAssetCache()
    private let lock = NSLock()
    private var assets: [String: AVURLAsset] = [:]
    private var insertionOrder: [String] = []

    func asset(forMediaPath path: String) -> AVURLAsset {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let key = "\(path)#\(modified)#\(size)"
        lock.lock()
        if let cached = assets[key] {
            insertionOrder.removeAll { $0 == key }
            insertionOrder.append(key)
            lock.unlock()
            return cached
        }
        lock.unlock()

        let created = AVURLAsset(url: URL(fileURLWithPath: path))
        lock.lock()
        if let raced = assets[key] {
            lock.unlock()
            return raced
        }
        assets[key] = created
        insertionOrder.append(key)
        if insertionOrder.count > 96, let oldest = insertionOrder.first {
            insertionOrder.removeFirst()
            assets.removeValue(forKey: oldest)
        }
        lock.unlock()
        return created
    }
}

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
        let playbackRanges = TimelineMapper.ranges(for: clips)
        let hasOverlaps = clips.indices.contains { TimelineMapper.overlap(after: $0, in: clips) > 0.001 }
        var primaryScreenTrack: AVMutableCompositionTrack?
        var screenTracks: [AVMutableCompositionTrack] = []
        var cameraTracks: [AVMutableCompositionTrack] = []
        var clipVideoTrackIDs: [UUID: CMPersistentTrackID] = [:]
        var clipCameraTrackIDs: [UUID: CMPersistentTrackID] = [:]
        var screenLaneEnd: [Double] = []
        var cameraLaneEnd: [Double] = []
        var sharedCameraTrack: AVMutableCompositionTrack?
        var sharedAudioTracks: [CMPersistentTrackID: AVMutableCompositionTrack] = [:]
        var audioLaneEnd: [Double] = []
        var audioLaneTracks: [AVMutableCompositionTrack] = []
        var audioLaneParameters: [Int: AVMutableAudioMixInputParameters] = [:]
        var naturalSize = CGSize(width: 1280, height: 720)
        var foundNaturalSize = false

        // Cuts can share one video/audio lane exactly as before. True overlaps
        // cannot: two clips must be decodable at the same composition time, so
        // overlapped projects use reusable parallel lanes and the custom compositor
        // blends their simultaneous frames. This keeps ordinary cut-only projects
        // on the older cheaper single-track composition path.
        if !hasOverlaps {
            primaryScreenTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            if let primaryScreenTrack { screenTracks = [primaryScreenTrack] }
        }
        if !hasOverlaps, primaryScreenTrack == nil {
            throw StudioError.exportFailed("Could not create the screen composition track.")
        }

        var audioMixParameters: [AVMutableAudioMixInputParameters] = []
        var clipAudioParameters: [CMPersistentTrackID: AVMutableAudioMixInputParameters] = [:]
        for (index, clip) in clips.enumerated() {
            guard FileManager.default.fileExists(atPath: clip.mediaPath) else {
                throw StudioError.invalidProject("Missing media file: \(clip.mediaPath)")
            }
            let asset = CompositionAssetCache.shared.asset(forMediaPath: clip.mediaPath)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let sourceScreenTrack = videoTracks.first else { throw StudioError.noVideoTrack }

            if !foundNaturalSize {
                let size = try await sourceScreenTrack.load(.naturalSize)
                naturalSize = CGSize(width: abs(size.width), height: abs(size.height))
                foundNaturalSize = true
            }

            let playbackDuration = max(0.05, clip.playbackDuration)
            let insertion = playbackRanges[index].start
            let screenDestination: AVMutableCompositionTrack
            if hasOverlaps {
                // Reuse lanes once their previous clip ends. Ordinary adjacent
                // crossfades therefore need only two video decoders in the overlap
                // instead of one decoder lane for every clip in the project.
                let laneIndex = screenLaneEnd.firstIndex { $0 <= insertion + 0.001 }
                if let laneIndex, laneIndex < screenTracks.count {
                    screenDestination = screenTracks[laneIndex]
                    screenLaneEnd[laneIndex] = insertion + playbackDuration
                } else {
                    guard let created = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                        throw StudioError.exportFailed("Could not create an overlapping screen composition track.")
                    }
                    screenDestination = created
                    screenTracks.append(created)
                    screenLaneEnd.append(insertion + playbackDuration)
                }
                clipVideoTrackIDs[clip.id] = screenDestination.trackID
                if primaryScreenTrack == nil { primaryScreenTrack = screenDestination }
            } else if let primaryScreenTrack {
                screenDestination = primaryScreenTrack
            } else {
                throw StudioError.exportFailed("Could not create the screen composition track.")
            }
            try await insertScaled(
                sourceTrack: sourceScreenTrack,
                into: screenDestination,
                sourceStart: clip.sourceStart,
                sourceEnd: clip.sourceEnd,
                insertion: insertion,
                playbackDuration: playbackDuration
            )

            if videoTracks.count > 1 {
                let cameraDestination: AVMutableCompositionTrack?
                let cameraDelay = max(-0.75, min(0.75, document.settings.cameraDelay))
                let cameraInsertion = max(0, insertion + max(0, -cameraDelay))
                if hasOverlaps {
                    let laneIndex = cameraLaneEnd.firstIndex { $0 <= cameraInsertion + 0.001 }
                    if let laneIndex, laneIndex < cameraTracks.count {
                        cameraDestination = cameraTracks[laneIndex]
                        cameraLaneEnd[laneIndex] = cameraInsertion + playbackDuration
                    } else {
                        cameraDestination = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                        if let cameraDestination {
                            cameraTracks.append(cameraDestination)
                            cameraLaneEnd.append(cameraInsertion + playbackDuration)
                        }
                    }
                    if let cameraDestination {
                        clipCameraTrackIDs[clip.id] = cameraDestination.trackID
                    }
                } else {
                    if sharedCameraTrack == nil {
                        sharedCameraTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
                        if let sharedCameraTrack { cameraTracks = [sharedCameraTrack] }
                    }
                    cameraDestination = sharedCameraTrack
                }
                if let cameraDestination {
                    try? await insertScaled(
                        sourceTrack: videoTracks[1],
                        into: cameraDestination,
                        sourceStart: clip.sourceStart + max(0, cameraDelay),
                        sourceEnd: clip.sourceEnd,
                        insertion: cameraInsertion,
                        playbackDuration: playbackDuration
                    )
                }
            }

            let overlapIn = index > 0 ? TimelineMapper.overlap(after: index - 1, in: clips) : 0
            let overlapOut = TimelineMapper.overlap(after: index, in: clips)
            for sourceAudioTrack in try await asset.loadTracks(withMediaType: .audio) {
                let destination: AVMutableCompositionTrack?
                var overlapLaneIndex: Int?
                if hasOverlaps {
                    // Audio needs parallel lanes only while clips genuinely
                    // coexist. Mark a lane busy immediately after allocation so
                    // multiple audio channels from the same clip never share one
                    // lane, while later non-overlapping clips reuse it instead of
                    // growing the composition linearly with clip count.
                    let laneIndex = audioLaneEnd.firstIndex { $0 <= insertion + 0.001 }
                    if let laneIndex, laneIndex < audioLaneTracks.count {
                        destination = audioLaneTracks[laneIndex]
                        audioLaneEnd[laneIndex] = insertion + playbackDuration
                        overlapLaneIndex = laneIndex
                    } else {
                        destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                        if let created = destination {
                            audioLaneTracks.append(created)
                            audioLaneEnd.append(insertion + playbackDuration)
                            overlapLaneIndex = audioLaneEnd.count - 1
                        }
                    }
                } else {
                    let key = sourceAudioTrack.trackID
                    if sharedAudioTracks[key] == nil {
                        sharedAudioTracks[key] = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                    }
                    destination = sharedAudioTracks[key]
                }
                if let destination {
                    try? await insertScaled(
                        sourceTrack: sourceAudioTrack,
                        into: destination,
                        sourceStart: clip.sourceStart,
                        sourceEnd: clip.sourceEnd,
                        insertion: insertion,
                        playbackDuration: playbackDuration
                    )
                    let parameters: AVMutableAudioMixInputParameters
                    if hasOverlaps, let overlapLaneIndex {
                        if let existing = audioLaneParameters[overlapLaneIndex] {
                            parameters = existing
                        } else {
                            let created = AVMutableAudioMixInputParameters(track: destination)
                            audioLaneParameters[overlapLaneIndex] = created
                            audioMixParameters.append(created)
                            parameters = created
                        }
                    } else if !hasOverlaps, let existing = clipAudioParameters[sourceAudioTrack.trackID] {
                        parameters = existing
                    } else {
                        let created = AVMutableAudioMixInputParameters(track: destination)
                        if !hasOverlaps { clipAudioParameters[sourceAudioTrack.trackID] = created }
                        audioMixParameters.append(created)
                        parameters = created
                    }
                    applyClipVolume(
                        parameters: parameters,
                        clip: clip,
                        insertion: insertion,
                        playbackDuration: playbackDuration,
                        overlapIn: overlapIn,
                        overlapOut: overlapOut
                    )
                }
            }
        }

        guard let screenTrack = primaryScreenTrack else {
            throw StudioError.exportFailed("Could not create the screen composition track.")
        }
        let cameraTrack = cameraTracks.first
        let timelineDuration = max(0.05, TimelineMapper.duration(for: clips))

        // Ducking is planned once per composition rather than inside the music
        // loop. Voiceover segments are direct narration ranges; transcript timing
        // and adaptive microphone-track analysis provide narration evidence for
        // the screen recording itself.
        let narrationRanges = document.settings.audioDuckingEnabled ? await narrationIntervals(document: document, clips: clips) : []

        for segment in document.audioSegments {
            guard FileManager.default.fileExists(atPath: segment.mediaPath) else { continue }
            let asset = CompositionAssetCache.shared.asset(forMediaPath: segment.mediaPath)
            guard let sourceAudioTrack = try await asset.loadTracks(withMediaType: .audio).first,
                  let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            let duration = max(0.05, (segment.sourceEnd - segment.sourceStart) / max(0.1, segment.speed))
            try? await insertScaled(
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
                      let playbackTime = TimelineMapper.playbackTime(forSourceTime: event.time, in: clips) else { return nil }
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
                    duration: timelineDuration,
                    volume: clickVolume,
                    composition: composition,
                    audioMixParameters: &audioMixParameters
                )
            } else {
                let clickURL = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-clicks-\(UUID().uuidString).wav")
                try? ClickSoundSynth.write(events: playbackClickEvents, duration: timelineDuration, to: clickURL, style: document.settings.clickSoundStyle)
                if FileManager.default.fileExists(atPath: clickURL.path) {
                    let clickAsset = AVURLAsset(url: clickURL)
                    if let sourceClickTrack = try await clickAsset.loadTracks(withMediaType: .audio).first,
                       let destination = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                        try? await insertScaled(
                            sourceTrack: sourceClickTrack,
                            into: destination,
                            sourceStart: 0,
                            sourceEnd: timelineDuration,
                            insertion: 0,
                            playbackDuration: timelineDuration
                        )
                        let parameters = AVMutableAudioMixInputParameters(track: destination)
                        parameters.setVolume(Float(clickVolume), at: .zero)
                        audioMixParameters.append(parameters)
                    }
                }
            }
        }

        let duration = timelineDuration
        let outputSize = makeOutputSize(naturalVideoSize: naturalSize, settings: document.settings)
        let videoRect = makeVideoRect(outputSize: outputSize, naturalVideoSize: naturalSize, settings: document.settings)
        let videoComposition = makeVideoComposition(
            duration: duration,
            outputSize: outputSize,
            videoRect: videoRect,
            naturalVideoSize: naturalSize,
            screenTrack: screenTrack,
            screenTracks: screenTracks,
            cameraTrack: cameraTrack,
            cameraTracks: cameraTracks,
            clipVideoTrackIDs: clipVideoTrackIDs,
            clipCameraTrackIDs: clipCameraTrackIDs,
            clips: clips,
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
                let asset = CompositionAssetCache.shared.asset(forMediaPath: clip.mediaPath)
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
            let asset = CompositionAssetCache.shared.asset(forMediaPath: mediaPath)
            guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio), !audioTracks.isEmpty else { continue }
            for track in audioTracks {
                let channels = await NarrationActivityAnalyzer.channelCount(for: track)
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
            let envelope = DuckEnvelope(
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

    private static func applyClipVolume(
        parameters: AVMutableAudioMixInputParameters,
        clip: TimelineClip,
        insertion: Double,
        playbackDuration: Double,
        overlapIn: Double = 0,
        overlapOut: Double = 0
    ) {
        let volume = Float(clip.muted ? 0 : max(0, min(2, clip.volume)))
        let startSeconds = max(0, insertion)
        let endSeconds = max(startSeconds, insertion + playbackDuration)
        let start = CMTime(seconds: startSeconds, preferredTimescale: 600)
        let end = CMTime(seconds: endSeconds, preferredTimescale: 600)
        let fadeIn = min(max(0, clip.fadeIn), playbackDuration)
        let fadeOut = min(max(0, clip.fadeOut), playbackDuration)
        let transitionIn = min(max(0, overlapIn), playbackDuration)
        let transitionOut = min(max(0, overlapOut), playbackDuration)

        guard transitionIn > 0.01 || transitionOut > 0.01 else {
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
            return
        }

        // Audio uses an equal-power crossfade while video uses a linear dissolve.
        // sqrt(in) and sqrt(1-out) keep perceived loudness steadier than two
        // linear gain ramps, especially on independent music/system-audio beds.
        // Manual fadeIn/fadeOut remain multiplicative user trims above that.
        func gain(at time: Double) -> Double {
            let elapsed = max(0, time - startSeconds)
            let remaining = max(0, endSeconds - time)
            var gain = 1.0
            if transitionIn > 0.01, elapsed < transitionIn {
                gain *= sqrt(max(0, min(1, elapsed / transitionIn)))
            }
            if transitionOut > 0.01, remaining < transitionOut {
                gain *= sqrt(max(0, min(1, remaining / transitionOut)))
            }
            if fadeIn > 0.01, elapsed < fadeIn {
                gain *= max(0, min(1, elapsed / fadeIn))
            }
            if fadeOut > 0.01, remaining < fadeOut {
                gain *= max(0, min(1, remaining / fadeOut))
            }
            return Double(volume) * gain
        }

        var points: [Double] = [startSeconds, endSeconds]
        for boundary in [startSeconds + transitionIn, endSeconds - transitionOut, startSeconds + fadeIn, endSeconds - fadeOut] {
            if boundary > startSeconds, boundary < endSeconds { points.append(boundary) }
        }
        if transitionIn > 0.01 {
            let step = max(0.04, transitionIn / 80)
            var sample = startSeconds + step
            while sample < min(endSeconds, startSeconds + transitionIn) {
                points.append(sample)
                sample += step
            }
        }
        if transitionOut > 0.01 {
            let overlapStart = max(startSeconds, endSeconds - transitionOut)
            let step = max(0.04, transitionOut / 80)
            var sample = overlapStart + step
            while sample < endSeconds {
                points.append(sample)
                sample += step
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
            parameters.setVolume(Float(gain(at: startSeconds)), at: start)
            return
        }
        parameters.setVolume(Float(gain(at: uniquePoints[0])), at: CMTime(seconds: uniquePoints[0], preferredTimescale: 600))
        for index in 0..<(uniquePoints.count - 1) {
            let rampStart = uniquePoints[index]
            let rampEnd = uniquePoints[index + 1]
            guard rampEnd - rampStart > 0.008 else { continue }
            parameters.setVolumeRamp(
                fromStartVolume: Float(gain(at: rampStart)),
                toEndVolume: Float(gain(at: rampEnd)),
                timeRange: CMTimeRange(start: CMTime(seconds: rampStart, preferredTimescale: 600), end: CMTime(seconds: rampEnd, preferredTimescale: 600))
            )
        }
    }

    private static func insertScaled(
        sourceTrack: AVAssetTrack,
        into destination: AVMutableCompositionTrack,
        sourceStart: Double,
        sourceEnd: Double,
        insertion: Double,
        playbackDuration: Double
    ) async throws {
        // Project packages are user-editable JSON and recovered sessions can be
        // interrupted before their trim metadata is repaired. Intersect the
        // requested source range with the real asset track instead of letting
        // one out-of-range tail invalidate the entire composition.
        let trackRange = try await sourceTrack.load(.timeRange)
        let trackStart = trackRange.start.seconds
        let trackEnd = trackRange.end.seconds
        let requestedSourceDuration = max(0.05, sourceEnd - sourceStart)
        let clampedStart = min(max(sourceStart, trackStart), trackEnd)
        let clampedEnd = min(max(sourceEnd, trackStart), trackEnd)
        guard clampedEnd - clampedStart > 0.01 else { return }
        let sourceDuration = clampedEnd - clampedStart
        let sourceRange = CMTimeRange(
            start: CMTime(seconds: clampedStart, preferredTimescale: 600),
            duration: CMTime(seconds: sourceDuration, preferredTimescale: 600)
        )
        let insertionTime = CMTime(seconds: insertion, preferredTimescale: 600)
        try destination.insertTimeRange(sourceRange, of: sourceTrack, at: insertionTime)
        let insertedRange = CMTimeRange(start: insertionTime, duration: sourceRange.duration)
        let rateRatio = playbackDuration / requestedSourceDuration
        let scaledDuration = CMTime(seconds: max(0.05, sourceDuration * rateRatio), preferredTimescale: 600)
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
        screenTracks: [AVMutableCompositionTrack],
        cameraTrack: AVMutableCompositionTrack?,
        cameraTracks: [AVMutableCompositionTrack],
        clipVideoTrackIDs: [UUID: CMPersistentTrackID],
        clipCameraTrackIDs: [UUID: CMPersistentTrackID],
        clips: [TimelineClip],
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
            clips: clips,
            settings: document.settings,
            clipVideoTrackIDs: clipVideoTrackIDs,
            clipCameraTrackIDs: clipCameraTrackIDs
        ))

        let composition = AVMutableVideoComposition()
        composition.customVideoCompositorClass = StudioVideoCompositor.self
        composition.renderSize = outputSize
        composition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(10, min(120, document.settings.exportFrameRate))))
        composition.renderScale = 1

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: max(0.05, duration), preferredTimescale: 600))
        var layerInstructions = screenTracks.map { AVMutableVideoCompositionLayerInstruction(assetTrack: $0) }
        layerInstructions += cameraTracks.map { AVMutableVideoCompositionLayerInstruction(assetTrack: $0) }
        if layerInstructions.isEmpty {
            layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: screenTrack)]
            if let cameraTrack {
                layerInstructions.append(AVMutableVideoCompositionLayerInstruction(assetTrack: cameraTrack))
            }
        }
        instruction.layerInstructions = layerInstructions
        composition.instructions = [instruction]
        return composition
    }

    private static func even(_ value: CGFloat) -> CGFloat {
        CGFloat(max(2, Int(value) & ~1))
    }
}
