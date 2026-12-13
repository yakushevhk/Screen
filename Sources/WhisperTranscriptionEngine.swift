import Foundation

enum WhisperTranscriptionEngine {
    private static let modelName = "ggml-tiny.en.bin"
    private static let modelURL = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en.bin")!

    static var isAvailable: Bool { whisperExecutable() != nil && MediaTools.ffmpegPath() != nil }

    static func transcribe(url: URL) async throws -> [TranscriptWord] {
        guard let executable = whisperExecutable() else {
            throw TranscriptionError.unavailable
        }
        guard let ffmpeg = MediaTools.ffmpegPath() else {
            throw TranscriptionError.failed("Whisper fallback requires the open-source FFmpeg executable.")
        }
        let model = try await ensureModel()
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-whisper-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let wav = work.appendingPathComponent("audio.wav")
        try runProcess(executable: ffmpeg, arguments: [
            "-hide_banner", "-loglevel", "error", "-y",
            "-i", url.path,
            "-vn", "-ac", "1", "-ar", "16000", "-f", "wav", wav.path
        ], timeout: 60)

        let outputBase = work.appendingPathComponent("transcript")
        let arguments = ["-m", model.path, "-f", wav.path, "-osrt", "-of", outputBase.path, "-l", "en", "-ml", "1", "-sow", "-np"]
        try runProcess(executable: executable, arguments: arguments, timeout: 240)
        let srtURL = outputBase.appendingPathExtension("srt")
        guard let text = try? String(contentsOf: srtURL, encoding: .utf8), !text.isEmpty else {
            return []
        }
        return parseSRT(text)
    }

    private static func whisperExecutable() -> String? {
        for path in [
            "/opt/homebrew/bin/whisper-cli",
            "/opt/homebrew/bin/whisper-cpp",
            "/usr/local/bin/whisper-cli",
            "/usr/local/bin/whisper-cpp"
        ] where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return Bundle.main.path(forResource: "whisper-cli", ofType: nil)
    }

    private static func ensureModel() async throws -> URL {
        let directories = [
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("OpenStudioNative", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/whisper.cpp", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew/share/whisper.cpp/models", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/share/whisper.cpp/models", isDirectory: true)
        ].compactMap { $0 }
        for directory in directories {
            let candidate = directory.appendingPathComponent(modelName)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        guard let directory = directories.first else {
            throw TranscriptionError.failed("Could not create the Whisper model directory.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(modelName)
        let temporary = directory.appendingPathComponent(modelName + ".download")
        try? FileManager.default.removeItem(at: temporary)
        let (downloaded, response) = try await URLSession.shared.download(from: modelURL)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw TranscriptionError.failed("Could not download the open-source Whisper speech model.")
        }
        try FileManager.default.moveItem(at: downloaded, to: temporary)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    private static func runProcess(executable: String, arguments: [String], timeout: TimeInterval) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if process.isRunning {
            process.terminate()
            throw TranscriptionError.failed("Whisper transcription timed out.")
        }
        guard process.terminationStatus == 0 else {
            let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "Whisper transcription failed."
            throw TranscriptionError.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func parseSRT(_ text: String) -> [TranscriptWord] {
        var output: [TranscriptWord] = []
        for block in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n") {
            let lines = block.split(whereSeparator: \.isNewline).map(String.init)
            guard let timeIndex = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[timeIndex].components(separatedBy: "-->")
            guard parts.count == 2,
                  let start = parseTime(parts[0]),
                  let end = parseTime(parts[1]) else { continue }
            let caption = lines.dropFirst(timeIndex + 1).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !caption.isEmpty else { continue }
            output.append(TranscriptWord(word: caption, start: start, end: max(start + 0.1, end), confidence: 0.75))
        }
        return output.sorted { $0.start < $1.start }
    }

    private static func parseTime(_ value: String) -> Double? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        let pieces = trimmed.replacingOccurrences(of: ",", with: ".").split(separator: ":")
        guard pieces.count == 3,
              let hours = Double(pieces[0]),
              let minutes = Double(pieces[1]),
              let seconds = Double(pieces[2]) else { return nil }
        return hours * 3600 + minutes * 60 + seconds
    }
}
