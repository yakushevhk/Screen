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
        // FFmpeg writes silencedetect results to stderr. A pipe that is only
        // drained after termination can deadlock on long recordings once the
        // pipe buffer fills, so diagnostics are spooled to a temporary file.
        let stderrURL = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-silence-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = [
                "-hide_banner", "-nostats",
                "-i", url.path,
                "-af", "silencedetect=noise=\(thresholdDB)dB:d=\(minimumDuration)",
                "-f", "null", "-"
            ]
            process.standardError = stderrHandle
            process.standardOutput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                stderrHandle.closeFile()
                try? FileManager.default.removeItem(at: stderrURL)
                continuation.resume(throwing: error)
                return
            }
            process.terminationHandler = { process in
                stderrHandle.closeFile()
                let text = (try? String(contentsOf: stderrURL, encoding: .utf8)) ?? ""
                try? FileManager.default.removeItem(at: stderrURL)
                guard process.terminationStatus == 0 else {
                    continuation.resume(throwing: StudioError.exportFailed("FFmpeg silence detection failed: \(text.suffix(500))"))
                    return
                }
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
        // Removal operates in immutable source time. Playback-time objects that
        // depend on source media (captions, cursor events, click effects) can
        // therefore be remapped through the resulting clip list instead of
        // drifting out of sync. Padding is applied inward on both sides because
        // aggressively cutting exactly at FFmpeg's measured noise boundary makes
        // speech feel clipped; tiny edge fragments are discarded rather than
        // producing visually confusing sub-frame timeline clips.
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
