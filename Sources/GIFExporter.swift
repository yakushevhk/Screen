import Foundation

enum GIFExporter {
    static func export(document: ProjectDocument, output: URL, renderedSource: URL? = nil, progress: @escaping (Double) -> Void) async throws {
        guard let ffmpeg = ffmpegPath() else {
            throw StudioError.exportFailed("GIF export requires the open-source FFmpeg executable. Install it with `brew install ffmpeg`.")
        }
        let temporary: URL
        if let renderedSource {
            temporary = renderedSource
        } else {
            temporary = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-gif-\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try await ExportEngine.export(document: document, output: temporary, format: .mp4) { value in
                progress(value * 0.72)
            }
        }

        try? FileManager.default.removeItem(at: output)
        let fps = max(15, min(30, Int(document.settings.exportFrameRate.rounded())))
        let targetShortSide: Int
        if document.settings.exportWidth > 0 {
            targetShortSide = Int(document.settings.exportWidth)
        } else {
            switch document.settings.exportResolution.lowercased() {
            case "720p", "720": targetShortSide = 720
            case "1440p", "1440": targetShortSide = 1440
            case "4k", "2160p", "2160": targetShortSide = 2160
            default: targetShortSide = 720
            }
        }
        var width = targetShortSide
        var height = -2
        if let size = probeVideoSize(url: temporary) {
            let landscape = size.width >= size.height
            let scale = Double(max(size.width, size.height)) / Double(min(size.width, size.height))
            if document.settings.exportWidth > 0 {
                width = targetShortSide
                height = -2
            } else if landscape {
                height = targetShortSide
                width = Int((Double(targetShortSide) * scale / 2).rounded()) * 2
            } else {
                width = targetShortSide
                height = Int((Double(targetShortSide) * scale / 2).rounded()) * 2
            }
        }
        let quality = document.settings.exportQuality.lowercased()
        let paletteStats = quality == "studio" || quality == "high" ? "full" : "diff"
        let dither = quality == "studio" || quality == "high" ? "floyd_steinberg" : "bayer:bayer_scale=4"
        let loop = document.settings.exportGIFLoop ? "0" : "-1"
        let filter = "fps=\(fps),scale=\(width):\(height):flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=\(paletteStats)[p];[s1][p]paletteuse=dither=\(dither):diff_mode=rectangle"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-i", temporary.path, "-filter_complex", filter, "-loop", loop, output.path]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: output.path) else {
            let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "FFmpeg GIF encoding failed."
            throw StudioError.exportFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        progress(1)
    }

    private static func probeVideoSize(url: URL) -> CGSize? {
        guard let ffmpeg = ffmpegPath() else { return nil }
        let ffprobe = ffmpeg.replacingOccurrences(of: "ffmpeg", with: "ffprobe")
        guard FileManager.default.isExecutableFile(atPath: ffprobe) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height", "-of", "csv=p=0:s=x", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try? process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parts = text.split(separator: "x").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else { return nil }
        return CGSize(width: parts[0], height: parts[1])
    }

    private static func ffmpegPath() -> String? {
        for path in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }
}
