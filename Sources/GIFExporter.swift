import Foundation

enum GIFExporter {
    static func export(document: ProjectDocument, output: URL, progress: @escaping (Double) -> Void) async throws {
        guard let ffmpeg = ffmpegPath() else {
            throw StudioError.exportFailed("GIF export requires the open-source FFmpeg executable. Install it with `brew install ffmpeg`.")
        }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-gif-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: temporary) }

        try await ExportEngine.export(document: document, output: temporary, format: .mp4) { value in
            progress(value * 0.72)
        }

        try? FileManager.default.removeItem(at: output)
        let fps = max(10, min(30, Int(document.settings.exportFrameRate / 2)))
        let width = document.settings.exportWidth > 0 ? Int(document.settings.exportWidth) : 960
        let filter = "fps=\(fps),scale=\(width):-1:flags=lanczos,split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-hide_banner", "-loglevel", "error", "-y", "-i", temporary.path, "-filter_complex", filter, "-loop", "0", output.path]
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

    private static func ffmpegPath() -> String? {
        for path in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }
}
