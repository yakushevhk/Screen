import Foundation
import AVFoundation

enum StudioExportFormat: String, Codable, CaseIterable, Hashable {
    case mp4
    case hevc
    case proRes
    case gif

    var fileExtension: String {
        switch self {
        case .mp4, .hevc: return "mp4"
        case .proRes: return "mov"
        case .gif: return "gif"
        }
    }
}

enum ExportEngine {
    static func export(
        document: ProjectDocument,
        output: URL,
        format: StudioExportFormat = .mp4,
        progress: @escaping (Double) -> Void
    ) async throws {
        if format == .gif {
            try await GIFExporter.export(document: document, output: output, progress: progress)
            return
        }

        try? FileManager.default.removeItem(at: output)
        let studioComposition = try await CompositionEngine.compose(document: document)
        guard let exportSession = AVAssetExportSession(asset: studioComposition.asset, presetName: preset(for: format, quality: document.settings.exportQuality)) else {
            throw StudioError.exportFailed("Could not create the export session.")
        }
        exportSession.videoComposition = studioComposition.videoComposition
        exportSession.audioMix = studioComposition.audioMix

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
        if document.settings.enhanceAudio {
            try MediaTools.enhanceAudioInPlace(url: output)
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
