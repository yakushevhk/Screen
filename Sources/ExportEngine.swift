import Foundation
import AVFoundation
import VideoToolbox
import CoreMedia

enum StudioExportFormat: String, Codable, CaseIterable, Hashable {
    case mp4
    case hevc
    case proRes
    case gif
    case webm
    case apng

    var fileExtension: String {
        switch self {
        case .mp4, .hevc: return "mp4"
        case .proRes: return "mov"
        case .gif: return "gif"
        case .webm: return "webm"
        case .apng: return "apng"
        }
    }
}

enum ExportEngine {
    private static func debugLog(_ message: String) {
        if ProcessInfo.processInfo.environment["OPENSTUDIO_EXPORT_DEBUG"] != nil {
            FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        }
    }

    static func export(
        document: ProjectDocument,
        output: URL,
        format: StudioExportFormat = .mp4,
        progress: @escaping (Double) -> Void
    ) async throws {
        try Task.checkCancellation()
        if format == .gif {
            try await GIFExporter.export(document: document, output: output, progress: progress)
            return
        }

        let studioComposition = try await CompositionEngine.compose(document: document)
        try Task.checkCancellation()
        if format == .webm || format == .apng {
            try await exportFFmpegDelivery(document: document, composition: studioComposition, output: output, format: format, progress: progress)
            return
        }
        try await exportNonGIF(document: document, composition: studioComposition, output: output, format: format, progress: progress)
    }

    private static func audioFinishingNeeded(_ settings: ProjectSettings) -> Bool {
        settings.enhanceAudio || settings.audioLoudnessNormalizationEnabled || settings.audioNoiseReductionStrength > 0.01
    }

    /// Export several delivery formats from one composition. Sharing the composition is an
    /// intentional performance optimization: timeline construction and render-model setup happen
    /// once, while each hardware encode still receives exactly the same frame source.
    static func exportBatch(
        document: ProjectDocument,
        outputDirectory: URL,
        baseName: String,
        formats: [StudioExportFormat],
        progress: @escaping (Double) -> Void = { _ in }
    ) async throws -> [URL] {
        let uniqueFormats = formats.reduce(into: [StudioExportFormat]()) { result, format in
            if !result.contains(format) { result.append(format) }
        }
        guard !uniqueFormats.isEmpty else { return [] }
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let composition = try await CompositionEngine.compose(document: document)
        try Task.checkCancellation()
        var outputs: [URL] = []
        let cleanBaseName = baseName.isEmpty ? "openstudio-export" : baseName
        let usesFFmpegDelivery = uniqueFormats.contains(.webm) || uniqueFormats.contains(.apng)
        var sharedFFmpegMaster: URL?
        var sharedFFmpegMasterCleanup: URL?
        defer { if let sharedFFmpegMasterCleanup { try? FileManager.default.removeItem(at: sharedFFmpegMasterCleanup) } }
        if usesFFmpegDelivery {
            let master = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-delivery-master-\(UUID().uuidString).mov")
            try await exportNonGIF(document: document, composition: composition, output: master, format: .proRes, applyAudioFinishing: false) { value in
                progress(value * 0.34)
            }
            sharedFFmpegMaster = master
            sharedFFmpegMasterCleanup = master
        }
        let formatProgressSpan = usesFFmpegDelivery ? 0.66 / Double(uniqueFormats.count) : 1.0 / Double(uniqueFormats.count)
        let formatProgressOffset = usesFFmpegDelivery ? 0.34 : 0.0
        for (index, format) in uniqueFormats.enumerated() {
            try Task.checkCancellation()
            let output = outputDirectory.appendingPathComponent("\(cleanBaseName)-\(format.rawValue).\(format.fileExtension)")
            let offset = formatProgressOffset + Double(index) * formatProgressSpan
            let span = formatProgressSpan
            if format == .gif {
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-batch-\(UUID().uuidString).mp4")
                defer { try? FileManager.default.removeItem(at: temporary) }
                try await exportNonGIF(document: document, composition: composition, output: temporary, format: .mp4, applyAudioFinishing: false) { value in
                    progress(offset + value * span * 0.72)
                }
                try await GIFExporter.export(document: document, output: output, renderedSource: temporary) { value in
                    progress(offset + span * (0.72 + value * 0.28))
                }
            } else if format == .webm || format == .apng {
                try await exportFFmpegDelivery(document: document, composition: composition, output: output, format: format, master: sharedFFmpegMaster) { value in
                    progress(offset + value * span)
                }
            } else {
                try await exportNonGIF(document: document, composition: composition, output: output, format: format) { value in
                    progress(offset + value * span)
                }
            }
            outputs.append(output)
        }
        progress(1)
        return outputs
    }

    private static func exportNonGIF(
        document: ProjectDocument,
        composition: StudioComposition,
        output: URL,
        format: StudioExportFormat,
        applyAudioFinishing: Bool = true,
        progress: @escaping (Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: output)
        // `automatic` preserves the user's hardware-acceleration preference, while the
        // explicit `hardware` encoder choice forces VideoToolbox even if that preference
        // was left disabled for a software-oriented experiment. x264 manages encoding in
        // FFmpeg itself and therefore ignores the VideoToolbox flag.
        var effectiveDocument = document
        if effectiveDocument.settings.exportEncoder.lowercased() == "hardware" {
            effectiveDocument.settings.exportHardwareAcceleration = true
        }
        if format == .mp4, effectiveDocument.settings.exportEncoder.lowercased() == "x264-2pass" {
            try await exportX264TwoPass(document: effectiveDocument, composition: composition, output: output, progress: progress)
        } else {
        do {
            try await exportWithWriter(
                composition: composition,
                document: effectiveDocument,
                output: output,
                format: format,
                progress: progress
            )
        } catch {
            if error is CancellationError {
                try? FileManager.default.removeItem(at: output)
                throw error
            }
            debugLog("export: writer pipeline failed: \(error.localizedDescription); falling back")
            // AVAssetWriter exposes concrete bitrate/keyframe/hardware controls, but codec support
            // varies by machine. AVAssetExportSession remains the compatibility fallback.
            try? FileManager.default.removeItem(at: output)
            try await exportWithSession(
                composition: composition,
                document: effectiveDocument,
                output: output,
                format: format,
                progress: progress
            )
        }
        }
        if applyAudioFinishing, audioFinishingNeeded(effectiveDocument.settings) {
            try MediaTools.enhanceAudioInPlace(
                url: output,
                enhanceSpeech: effectiveDocument.settings.enhanceAudio,
                loudnessNormalizationEnabled: effectiveDocument.settings.audioLoudnessNormalizationEnabled,
                loudnessTargetLUFS: effectiveDocument.settings.audioLoudnessTargetLUFS,
                noiseReductionStrength: effectiveDocument.settings.audioNoiseReductionStrength
            )
        }
        if effectiveDocument.settings.exportChaptersEnabled {
            embedMarkerChapters(document: effectiveDocument, output: output, duration: composition.duration)
        }
        progress(1)
    }

    static func export(
        source: URL,
        output: URL,
        trimStart: Double,
        trimEnd: Double,
        zooms: [ZoomSegment],
        settings: ProjectSettings = ProjectSettings(),
        progress: @escaping (Double) -> Void
    ) async throws {
        let document = ProjectDocument(
            mediaPath: source.path,
            trimStart: trimStart,
            trimEnd: trimEnd,
            clips: [TimelineClip(mediaPath: source.path, sourceStart: trimStart, sourceEnd: trimEnd)],
            zooms: zooms,
            settings: settings
        )
        try await export(document: document, output: output, format: .mp4, progress: progress)
    }

    /// FFmpeg delivery formats. WebM and APNG are encoded from the same fully composited
    /// ProRes master used by batch delivery, avoiding a second pass through the Core Image
    /// render pipeline. WebM uses VP9/Opus for broad browser support; APNG is a lossless
    /// alpha-capable animated image format and intentionally carries no audio.
    private static func exportFFmpegDelivery(
        document: ProjectDocument,
        composition: StudioComposition,
        output: URL,
        format: StudioExportFormat,
        master suppliedMaster: URL? = nil,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard format == .webm || format == .apng else { return }
        guard let ffmpeg = ffmpegPath() else {
            throw StudioError.exportFailed("WebM and APNG export require the open-source FFmpeg executable. Install it with `brew install ffmpeg`.")
        }
        try? FileManager.default.removeItem(at: output)
        var temporaryMaster: URL?
        let master: URL
        if let suppliedMaster {
            master = suppliedMaster
        } else {
            let rendered = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-delivery-\(UUID().uuidString).mov")
            temporaryMaster = rendered
            try await exportNonGIF(document: document, composition: composition, output: rendered, format: .proRes, applyAudioFinishing: false) { value in
                progress(value * 0.72)
            }
            master = rendered
        }
        defer { if let temporaryMaster { try? FileManager.default.removeItem(at: temporaryMaster) } }

        let fps = max(10, min(120, Int(document.settings.exportFrameRate.rounded())))
        let rates = estimatedBitrates(settings: document.settings, outputSize: composition.outputSize)
        let quality = qualityValue(document.settings.exportQuality)
        var arguments: [String]
        if format == .webm {
            let crf = Int((42 - quality * 27).rounded())
            let cpuUsed: Int
            switch document.settings.exportQuality.lowercased() {
            case "draft", "low": cpuUsed = 4
            case "medium", "balanced": cpuUsed = 2
            case "studio", "maximum", "max": cpuUsed = 0
            default: cpuUsed = 1
            }
            arguments = [ffmpeg, "-hide_banner", "-y", "-i", master.path,
                "-map", "0:v:0", "-map", "0:a?",
                "-c:v", "libvpx-vp9", "-crf", "\(crf)", "-b:v", "0",
                "-deadline", "good", "-cpu-used", "\(cpuUsed)", "-row-mt", "1",
                "-pix_fmt", "yuv420p", "-r", "\(fps)",
                "-c:a", "libopus", "-b:a", "\(rates.audio)",
                output.path
            ]
        } else {
            arguments = [ffmpeg, "-hide_banner", "-y", "-i", master.path,
                "-map", "0:v:0",
                "-vf", "fps=\(fps),scale=trunc(iw/2)*2:trunc(ih/2)*2:flags=lanczos",
                "-c:v", "apng", "-pred", "mixed", "-plays", "0", "-an",
                output.path
            ]
        }
        progress(0.8)
        do {
            try await CancellableProcessRunner.run(executable: ffmpeg, arguments: Array(arguments.dropFirst()), failure: "FFmpeg \(format.rawValue) export failed")
        } catch {
            if error is CancellationError {
                try? FileManager.default.removeItem(at: output)
            }
            throw error
        }
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw StudioError.exportFailed("FFmpeg did not create the \(format.rawValue.uppercased()) output file.")
        }
        if format == .webm, audioFinishingNeeded(document.settings) {
            try MediaTools.enhanceAudioInPlace(
                url: output,
                enhanceSpeech: document.settings.enhanceAudio,
                loudnessNormalizationEnabled: document.settings.audioLoudnessNormalizationEnabled,
                loudnessTargetLUFS: document.settings.audioLoudnessTargetLUFS,
                noiseReductionStrength: document.settings.audioNoiseReductionStrength
            )
        }
        progress(0.98)
    }

    /// High-quality software H.264 path. The visual timeline is rendered once to a ProRes
    /// intermediate, then x264 performs true two-pass bitrate allocation. This is slower than
    /// VideoToolbox but is the appropriate competitor-grade option when compression efficiency
    /// matters more than export wall time.
    private static func exportX264TwoPass(
        document: ProjectDocument,
        composition: StudioComposition,
        output: URL,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard let ffmpeg = ffmpegPath() else {
            throw StudioError.exportFailed("Two-pass x264 export requires the open-source FFmpeg executable. Install it with `brew install ffmpeg`.")
        }
        let workDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-x264-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workDirectory) }
        let intermediate = workDirectory.appendingPathComponent("master.mov")
        try await exportNonGIF(document: document, composition: composition, output: intermediate, format: .proRes, applyAudioFinishing: false) { value in
            progress(value * 0.58)
        }

        let rates = estimatedBitrates(settings: document.settings, outputSize: composition.outputSize)
        let fps = max(10, min(120, Int(document.settings.exportFrameRate.rounded())))
        let keyframes = max(1, Int((document.settings.exportFrameRate * document.settings.exportKeyframeSeconds).rounded()))
        let passlog = workDirectory.appendingPathComponent("x264pass").path
        let commonInput = ["-hide_banner", "-y", "-i", intermediate.path]
        let firstPass = [ffmpeg]
            + commonInput
            + ["-map", "0:v:0", "-c:v", "libx264", "-preset", "slow", "-b:v", "\(rates.video)", "-pix_fmt", "yuv420p", "-r", "\(fps)", "-g", "\(keyframes)", "-pass", "1", "-passlogfile", passlog, "-an", "-f", "null", "/dev/null"]
        progress(0.62)
        try await CancellableProcessRunner.run(executable: ffmpeg, arguments: Array(firstPass.dropFirst()), failure: "x264 analysis pass failed")
        let secondPass = [ffmpeg]
            + commonInput
            + ["-map", "0:v:0", "-map", "0:a?", "-c:v", "libx264", "-preset", "slow", "-b:v", "\(rates.video)", "-pass", "2", "-passlogfile", passlog, "-pix_fmt", "yuv420p", "-r", "\(fps)", "-g", "\(keyframes)", "-c:a", "aac", "-b:a", "\(rates.audio)", "-movflags", "+faststart", output.path]
        progress(0.72)
        do {
            try await CancellableProcessRunner.run(executable: ffmpeg, arguments: Array(secondPass.dropFirst()), failure: "x264 encoding pass failed")
        } catch {
            if error is CancellationError {
                try? FileManager.default.removeItem(at: output)
            }
            throw error
        }
        guard FileManager.default.fileExists(atPath: output.path) else {
            throw StudioError.exportFailed("Two-pass x264 export did not create an output file.")
        }
        progress(0.96)
    }

    private static func ffmpegPath() -> String? {
        for path in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func estimatedBitrates(settings: ProjectSettings, outputSize: CGSize) -> (video: Int, audio: Int) {
        let fps = max(1, min(120, settings.exportFrameRate))
        let audio = Int(max(96, min(320, settings.exportAudioBitrateKbps))) * 1000
        if settings.exportBitrateMbps > 0 {
            return (Int(settings.exportBitrateMbps * 1_000_000), audio)
        }
        let quality = qualityValue(settings.exportQuality)
        let hevc = settings.exportCodec.lowercased() == "hevc" || settings.exportCodec.lowercased() == "h265"
        let bitsPerPixelFrame = (hevc ? 0.022 : 0.03) + (hevc ? 0.085 : 0.12) * quality
        let video = max(1_500_000, Int(Double(outputSize.width * outputSize.height) * fps * bitsPerPixelFrame))
        return (video, audio)
    }

    static func estimatedFileSizeBytes(settings: ProjectSettings, outputSize: CGSize, duration: Double) -> Int64 {
        let rates = estimatedBitrates(settings: settings, outputSize: outputSize)
        return Int64(Double(rates.video + rates.audio) * max(0, duration) / 8)
    }

    private static func embedMarkerChapters(document: ProjectDocument, output: URL, duration: Double) {
        let markers = document.interactionEvents.compactMap { event -> Double? in
            guard event.type == .marker else { return nil }
            return TimelineMapper.playbackTime(forSourceTime: event.time, in: document.clips)
        }.sorted().filter { $0 >= 0 && $0 < duration }
        guard !markers.isEmpty else { return }

        // Chapter sidecars use the timestamp format accepted by YouTube and common
        // publishing workflows. Embedding a chapter track is container-specific, so the
        // sidecar is intentionally portable and never risks corrupting the video file.
        let lines = markers.enumerated().map { index, time -> String in
            let total = max(0, Int(time.rounded(.down)))
            let minutes = total / 60
            let seconds = total % 60
            return String(format: "%02d:%02d Marker %d", minutes, seconds, index + 1)
        }
        let sidecar = output.deletingPathExtension().appendingPathExtension("chapters.txt")
        try? lines.joined(separator: "\n").write(to: sidecar, atomically: true, encoding: .utf8)
    }

    private static func exportWithWriter(
        composition: StudioComposition,
        document: ProjectDocument,
        output: URL,
        format: StudioExportFormat,
        progress: @escaping (Double) -> Void
    ) async throws {
        let asset = composition.asset
        let reader = try AVAssetReader(asset: asset)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard !videoTracks.isEmpty else { throw StudioError.noVideoTrack }
        let videoOutput = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        videoOutput.videoComposition = composition.videoComposition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw StudioError.exportFailed("Could not configure the video reader.") }
        reader.add(videoOutput)

        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        var audioOutput: AVAssetReaderAudioMixOutput?
        if !audioTracks.isEmpty {
            let outputAudio = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM
            ])
            outputAudio.audioMix = composition.audioMix
            outputAudio.alwaysCopiesSampleData = false
            if reader.canAdd(outputAudio) {
                reader.add(outputAudio)
                audioOutput = outputAudio
            }
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: fileType(for: format))
        writer.shouldOptimizeForNetworkUse = true
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings(for: format, settings: document.settings, outputSize: composition.outputSize))
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw StudioError.exportFailed("Could not configure the video encoder.") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let channels = audioTracks.count > 1 ? 2 : 2
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: Int(max(96, min(320, document.settings.exportAudioBitrateKbps))) * 1000
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        debugLog("export: configured reader/writer audio=\(audioOutput != nil)")
        guard reader.startReading(), writer.startWriting() else {
            throw reader.error ?? writer.error ?? StudioError.exportFailed("Could not start the hardware export pipeline.")
        }
        writer.startSession(atSourceTime: .zero)
        debugLog("export: session started")

        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await SampleBufferPump.pump(input: videoInput, output: videoOutput) { sample in
                    let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                    if seconds.isFinite, composition.duration > 0 {
                        progress(min(0.995, max(0, seconds / composition.duration)))
                    }
                }
            }
            if let audioInput, let audioOutput {
                group.addTask {
                    try await SampleBufferPump.pump(input: audioInput, output: audioOutput)
                }
            }
            try await group.waitForAll()
        }
        debugLog("export: pumps finished reader=\(reader.status.rawValue) writer=\(writer.status.rawValue)")
        if Task.isCancelled {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: output)
            throw CancellationError()
        }
        if reader.status == .failed {
            throw reader.error ?? StudioError.exportFailed("The export reader failed.")
        }
        if writer.status == .failed {
            throw writer.error ?? StudioError.exportFailed("The export writer failed.")
        }
        debugLog("export: finishing writer")
        await writer.finishWriting()
        debugLog("export: writer finished status=\(writer.status.rawValue)")
        guard writer.status == .completed else {
            throw writer.error ?? StudioError.exportFailed("The export writer did not complete.")
        }
    }

    private static func exportWithSession(
        composition: StudioComposition,
        document: ProjectDocument,
        output: URL,
        format: StudioExportFormat,
        progress: @escaping (Double) -> Void
    ) async throws {
        guard let exportSession = AVAssetExportSession(asset: composition.asset, presetName: preset(for: format, quality: document.settings.exportQuality)) else {
            throw StudioError.exportFailed("Could not create the export session.")
        }
        exportSession.videoComposition = composition.videoComposition
        exportSession.audioMix = composition.audioMix

        let progressTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { _ in
            progress(Double(exportSession.progress))
        }
        defer { progressTimer.invalidate() }

        if #available(macOS 15.0, *) {
            try await exportSession.export(to: output, as: fileType(for: format))
        } else {
            exportSession.outputURL = output
            exportSession.outputFileType = fileType(for: format)
            await withCheckedContinuation { continuation in
                exportSession.exportAsynchronously { continuation.resume() }
            }
            if exportSession.status != .completed {
                throw exportSession.error ?? StudioError.exportFailed("Export did not complete.")
            }
        }
    }

    private static func videoSettings(for format: StudioExportFormat, settings: ProjectSettings, outputSize: CGSize) -> [String: Any] {
        let codec: AVVideoCodecType
        switch format {
        case .hevc: codec = .hevc
        case .proRes: codec = .proRes422
        default:
            let requested = settings.exportCodec.lowercased()
            codec = (requested == "hevc" || requested == "h265") ? .hevc : .h264
        }
        let fps = max(1, min(120, settings.exportFrameRate))
        let width = Int(outputSize.width)
        let height = Int(outputSize.height)
        var result: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        guard format != .proRes else { return result }

        let rates = estimatedBitrates(settings: settings, outputSize: outputSize)
        let quality = qualityValue(settings.exportQuality)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: rates.video,
            AVVideoMaxKeyFrameIntervalKey: max(1, Int((fps * max(0.5, settings.exportKeyframeSeconds)).rounded())),
            AVVideoMaxKeyFrameIntervalDurationKey: max(0.5, settings.exportKeyframeSeconds),
            // Do not pass AVVideoQualityKey here. On macOS the property is
            // encoder-dependent and software H.264 (which virtualized or older
            // Macs can select even when hardware encoding is requested) raises
            // an uncatchable Objective-C exception during input creation. The
            // user's quality choice is already encoded in the calculated
            // bitrate, so dropping the redundant key preserves the intended
            // output while keeping export portable.
            AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
            AVVideoAllowFrameReorderingKey: true
        ]
        if codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        result[AVVideoCompressionPropertiesKey] = compression
        result[AVVideoEncoderSpecificationKey] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: settings.exportHardwareAcceleration
        ]
        return result
    }

    private static func qualityValue(_ quality: String) -> Double {
        switch quality.lowercased() {
        case "draft": return 0.45
        case "low": return 0.55
        case "medium", "balanced": return 0.7
        case "studio", "maximum", "max": return 0.95
        default: return 0.85
        }
    }

    private static func preset(for format: StudioExportFormat, quality: String) -> String {
        switch format {
        case .proRes:
            return AVAssetExportPresetAppleProRes422LPCM
        case .hevc:
            return AVAssetExportPresetHEVCHighestQuality
        default:
            switch quality.lowercased() {
            case "low", "draft":
                return AVAssetExportPresetLowQuality
            case "medium", "balanced":
                return AVAssetExportPresetMediumQuality
            default:
                return AVAssetExportPresetHighestQuality
            }
        }
    }

    private static func fileType(for format: StudioExportFormat) -> AVFileType {
        switch format {
        case .proRes:
            return .mov
        case .hevc:
            return .mp4
        default:
            return .mp4
        }
    }
}

private final class SampleBufferPump: @unchecked Sendable {
    private final class ResumeState {
        private let lock = NSLock()
        private var resumed = false

        func resume(_ continuation: CheckedContinuation<Void, Error>, result: Result<Void, Error>) {
            lock.lock()
            if resumed {
                lock.unlock()
                return
            }
            resumed = true
            lock.unlock()
            switch result {
            case .success:
                continuation.resume()
            case .failure(let error):
                continuation.resume(throwing: error)
            }
        }
    }

    static func pump(
        input: AVAssetWriterInput,
        output: AVAssetReaderOutput,
        progress: @escaping (CMSampleBuffer) -> Void = { _ in }
    ) async throws {
        let queue = DispatchQueue(label: "openstudio.export-pump.\(UUID().uuidString)", qos: .userInitiated)
        try await withCheckedThrowingContinuation { continuation in
            let state = ResumeState()
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    if Task.isCancelled {
                        state.resume(continuation, result: .failure(CancellationError()))
                        return
                    }
                    guard let sample = output.copyNextSampleBuffer() else {
                        input.markAsFinished()
                        state.resume(continuation, result: .success(()))
                        return
                    }
                    progress(sample)
                    guard input.append(sample) else {
                        state.resume(continuation, result: .failure(StudioError.exportFailed("The encoder rejected a media sample.")))
                        return
                    }
                }
            }
        }
    }
}
