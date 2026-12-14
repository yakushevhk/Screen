import AVFoundation

/// Standalone smoke harness for adaptive narration activity detection. The full
/// app test measures the final ducked export; this smaller harness isolates the
/// source-audio analysis so regressions identify whether detection itself or
/// composition gain automation failed.
@main
struct NarrationActivityTest {
    static func main() async {
        guard CommandLine.arguments.count > 1 else {
            FileHandle.standardError.write("usage: narration-activity-test media.wav\n".data(using: .utf8)!)
            Foundation.exit(2)
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first else {
            FileHandle.standardError.write("fixture has no audio track\n".data(using: .utf8)!)
            Foundation.exit(1)
        }
        let intervals = await NarrationActivityAnalyzer.activeIntervals(url: url, trackID: track.trackID)
        guard intervals.contains(where: { $0.start < 1.45 && $0.end > 1.9 }) else {
            FileHandle.standardError.write("active narration burst was not detected: \(intervals)\n".data(using: .utf8)!)
            Foundation.exit(1)
        }
        guard !intervals.contains(where: { $0.start < 0.8 }) else {
            FileHandle.standardError.write("silence/noise was incorrectly detected as narration: \(intervals)\n".data(using: .utf8)!)
            Foundation.exit(1)
        }
        print("narration-intervals \(intervals)")
    }
}
