import Foundation

enum MediaTools {
    private static func toolPath(named name: String, overrideVariable: String) -> String? {
        if let override = ProcessInfo.processInfo.environment[overrideVariable], !override.isEmpty,
           FileManager.default.isExecutableFile(atPath: override) {
            return override
        }
        let userLocal = "\(NSHomeDirectory())/.local/bin/\(name)"
        for path in ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", userLocal, "/usr/bin/\(name)"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let path = "\(directory)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    static func ffmpegPath() -> String? {
        toolPath(named: "ffmpeg", overrideVariable: "OPENSTUDIO_FFMPEG")
    }

    static func ffprobePath() -> String? {
        toolPath(named: "ffprobe", overrideVariable: "OPENSTUDIO_FFPROBE")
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
            let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(data: outputData, encoding: .utf8) ?? ""
            return max(0, text.split(whereSeparator: \.isNewline).count)
        } catch {
            return 0
        }
    }

    static func enhanceAudioInPlace(url: URL, enhanceSpeech: Bool = true, loudnessNormalizationEnabled: Bool = false, loudnessTargetLUFS: Double = -16, noiseReductionStrength: Double = 0) throws {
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
        var chain: [String] = []
        if enhanceSpeech {
            // Broad cleanup remains intentionally conservative: remove rumble and steady
            // recorder noise without imposing a heavy voice-over-artifact sound.
            chain += ["highpass=f=70", "afftdn=nf=-24"]
        }
        let noiseStrength = max(0, min(1, noiseReductionStrength))
        if noiseStrength > 0.01 {
            let reductionDb = 5 + noiseStrength * 15
            chain.append("afftdn=nr=\(String(format: "%.1f", reductionDb))")
        }
        if loudnessNormalizationEnabled {
            let target = max(-30, min(-6, loudnessTargetLUFS))
            chain.append("loudnorm=I=\(String(format: "%.1f", target)):TP=-1.5:LRA=11")
        } else if enhanceSpeech {
            chain.append("loudnorm=I=-16:TP=-1.5:LRA=11")
        }
        guard !chain.isEmpty else {
            try? FileManager.default.moveItem(at: backup, to: url)
            return
        }
        let filter = "\(inputs)\(mix)\(chain.joined(separator: ","))[aout]"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-y",
            "-i", backup.path,
            "-filter_complex", filter,
            "-map", "0:v:0", "-map", "[aout]",
            "-c:v", "copy",
            "-c:a", url.pathExtension.lowercased() == "webm" ? "libopus" : "aac",
            "-b:a", url.pathExtension.lowercased() == "webm" ? "160k" : "192k",
            temporary.path
        ]
        let stderr = Pipe()
        process.standardError = stderr
        try process.run()
        // Keep the encoder's stderr pipe drained during long mastering passes;
        // otherwise a verbose FFmpeg diagnostic stream can deadlock the export.
        let stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: temporary.path) else {
            try? FileManager.default.moveItem(at: backup, to: url)
            let message = String(data: stderrData, encoding: .utf8) ?? "FFmpeg audio enhancement failed."
            throw StudioError.exportFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        try FileManager.default.moveItem(at: temporary, to: url)
        try? FileManager.default.removeItem(at: backup)
    }
}
