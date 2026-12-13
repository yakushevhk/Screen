import Foundation

struct SilenceRange: Hashable {
    var start: Double
    var end: Double
}

enum AudioAnalysisEngine {
    static func detectSilence(url: URL, thresholdDB: Double = -38, minimumDuration: Double = 0.65) async throws -> [SilenceRange] {
        guard let ffmpeg = MediaTools.ffmpegPath() else {
            throw StudioError.exportFailed("Silence detection requires the open-source FFmpeg executable. Install it with `brew install ffmpeg`.")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = [
                "-hide_banner", "-nostats",
                "-i", url.path,
                "-af", "silencedetect=noise=\(thresholdDB)dB:d=\(minimumDuration)",
                "-f", "null", "-"
            ]
            let stderr = Pipe()
            process.standardError = stderr
            process.standardOutput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }
            process.terminationHandler = { process in
                let text = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                continuation.resume(returning: parseSilence(text))
            }
        }
    }

    private static func parseSilence(_ log: String) -> [SilenceRange] {
        var ranges: [SilenceRange] = []
        var pendingStart: Double?
        for line in log.split(whereSeparator: \.isNewline) {
            if let value = firstNumber(after: "silence_start:", in: String(line)) {
                pendingStart = value
            }
            if let start = pendingStart, let end = firstNumber(after: "silence_end:", in: String(line)) {
                ranges.append(SilenceRange(start: start, end: end))
                pendingStart = nil
            }
        }
        return ranges
    }

    private static func firstNumber(after marker: String, in line: String) -> Double? {
        guard let range = line.range(of: marker) else { return nil }
        let tail = line[range.upperBound...]
        var token = ""
        var started = false
        for character in tail {
            if character.isNumber || character == "." || character == "-" {
                token.append(character)
                started = true
            } else if started {
                break
            }
        }
        return Double(token)
    }

    static func clipsByRemovingSilence(from clips: [TimelineClip], silence: [SilenceRange], padding: Double = 0.16) -> [TimelineClip] {
        clipsByRemovingRanges(from: clips, ranges: silence, padding: padding, minimumRemoval: 0.12)
    }

    static func clipsByRemovingRanges(from clips: [TimelineClip], ranges: [SilenceRange], padding: Double, minimumRemoval: Double) -> [TimelineClip] {
        var output: [TimelineClip] = []
        for clip in clips {
            let relevant = ranges
                .filter { $0.end > clip.sourceStart && $0.start < clip.sourceEnd }
                .map { SilenceRange(start: max(clip.sourceStart, $0.start + padding), end: min(clip.sourceEnd, $0.end - padding)) }
                .filter { $0.end > $0.start + minimumRemoval }
                .sorted { $0.start < $1.start }
            guard !relevant.isEmpty else {
                output.append(clip)
                continue
            }

            var cursor = clip.sourceStart
            for range in relevant {
                if range.start > cursor + 0.08 {
                    var part = clip
                    part.id = UUID()
                    part.sourceStart = cursor
                    part.sourceEnd = range.start
                    output.append(part)
                }
                cursor = max(cursor, range.end)
            }
            if clip.sourceEnd > cursor + 0.08 {
                var part = clip
                part.id = UUID()
                part.sourceStart = cursor
                part.sourceEnd = clip.sourceEnd
                output.append(part)
            }
        }
        return output.isEmpty ? clips : output
    }
}
