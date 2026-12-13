import Foundation

enum MediaTools {
    static func ffmpegPath() -> String? {
        for path in ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/usr/bin/ffmpeg"] where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func ffprobePath() -> String? {
        for path in ["/opt/homebrew/bin/ffprobe", "/usr/local/bin/ffprobe", "/usr/bin/ffprobe"] where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func audioStreamCount(url: URL) -> Int {
        guard let ffprobe = ffprobePath() else { return 1 }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = ["-v", "error", "-select_streams", "a", "-show_entries", "stream=index", "-of", "csv=p=0", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return max(0, text.split(whereSeparator: \.isNewline).count)
        } catch {
            return 0
        }
    }

    static func enhanceAudioInPlace(url: URL) throws {
        guard let ffmpeg = ffmpegPath() else {
            throw StudioError.exportFailed("Audio enhancement requires the open-source FFmpeg executable. Install it with `brew install ffmpeg`.")
        }
        let backup = url.deletingPathExtension().appendingPathExtension("before-enhancement.\(UUID().uuidString).\(url.pathExtension)")
        try FileManager.default.moveItem(at: url, to: backup)
        let temporary = url.deletingPathExtension().appendingPathExtension("enhanced-temp.\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: temporary) }

        let audioCount = max(0, audioStreamCount(url: backup))
        guard audioCount > 0 else {
            try? FileManager.default.moveItem(at: backup, to: url)
            return
        }

        let inputs = (0..<audioCount).map { "[0:a:\($0)]" }.joined()
        let mix = audioCount == 1 ? "" : "amix=inputs=\(audioCount):normalize=0,"
        let filter = "\(inputs)\(mix)highpass=f=70,afftdn=nf=-24,loudnorm=I=-16:TP=-1.5:LRA=11[aout]"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-y",
            "-i", backup.path,
            "-filter_complex", filter,
            "-map", "0:v:0", "-map", "[aout]",
            "-c:v", "copy", "-c:a", "aac", "-b:a", "192k",
            temporary.path
        ]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: temporary.path) else {
            try? FileManager.default.moveItem(at: backup, to: url)
            let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "FFmpeg audio enhancement failed."
            throw StudioError.exportFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try FileManager.default.moveItem(at: temporary, to: url)
        try? FileManager.default.removeItem(at: backup)
    }
}
