import AVFoundation

final class VoiceoverRecorder: NSObject, @unchecked Sendable {
    private var recorder: AVAudioRecorder?
    private var outputURL: URL?

    var isRecording: Bool { recorder?.isRecording ?? false }

    func start() throws {
        stop(discard: true)
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let directory = movies.appendingPathComponent("OpenStudio Native", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("Voiceover \(Int(Date().timeIntervalSince1970)).m4a")
        try? FileManager.default.removeItem(at: url)
        recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ])
        guard recorder?.record() == true else {
            throw StudioError.recorderFailed("Could not start the voiceover recorder.")
        }
        outputURL = url
    }

    func finish() -> URL? {
        recorder?.stop()
        let url = outputURL
        recorder = nil
        outputURL = nil
        return url
    }

    func stop(discard: Bool) {
        let url = outputURL
        recorder?.stop()
        recorder = nil
        outputURL = nil
        if discard, let url {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
