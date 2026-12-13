import Foundation

enum SRTExporter {
    static func makeSRT(transcript: [TranscriptWord], clips: [TimelineClip], duration: Double) -> String {
        let captions = CaptionEngine.captions(from: transcript, duration: duration)
        var output: [String] = []
        var index = 1
        for caption in captions {
            var ranges: [(start: Double, end: Double)] = []
            for clip in clips {
                if let start = TimelineMapper.playbackTime(forSourceTime: caption.start, clipID: clip.id, in: clips),
                   let end = TimelineMapper.playbackTime(forSourceTime: caption.end, clipID: clip.id, in: clips),
                   end > start {
                    ranges.append((start, end))
                }
            }
            if ranges.isEmpty, caption.end > caption.start {
                ranges = [(caption.start, caption.end)]
            }
            for range in ranges {
                output.append("\(index)\n\(timecode(range.start)) --> \(timecode(range.end))\n\(caption.text)\n")
                index += 1
            }
        }
        return output.joined(separator: "\n")
    }

    private static func timecode(_ seconds: Double) -> String {
        let millisecondsTotal = max(0, Int((seconds * 1000).rounded()))
        let hours = millisecondsTotal / 3_600_000
        let minutes = (millisecondsTotal % 3_600_000) / 60_000
        let secs = (millisecondsTotal % 60_000) / 1000
        let millis = millisecondsTotal % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, minutes, secs, millis)
    }
}
