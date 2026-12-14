import Foundation
import Speech

enum TranscriptionError: LocalizedError {
    case unavailable
    case notAuthorized
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Speech recognition is unavailable on this Mac."
        case .notAuthorized: return "Speech recognition permission is required for transcription."
        case .failed(let message): return message
        }
    }
}

enum TranscriptionEngine {
    static func transcribe(url: URL, locale: Locale = .current) async throws -> [TranscriptWord] {
        let prefersWhisper = (locale.language.languageCode?.identifier ?? "en").hasPrefix("en") && WhisperTranscriptionEngine.isAvailable
        if prefersWhisper {
            do {
                return try await WhisperTranscriptionEngine.transcribe(url: url)
            } catch {
                return try await transcribeWithSpeech(url: url, locale: locale)
            }
        }
        do {
            return try await transcribeWithSpeech(url: url, locale: locale)
        } catch {
            return try await WhisperTranscriptionEngine.transcribe(url: url)
        }
    }

    private static func transcribeWithSpeech(url: URL, locale: Locale) async throws -> [TranscriptWord] {
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(), recognizer.isAvailable else {
            throw TranscriptionError.unavailable
        }
        let authorized = await requestAuthorization()
        guard authorized else { throw TranscriptionError.notAuthorized }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        if #available(macOS 13.0, *) {
            request.addsPunctuation = true
        }

        return try await withCheckedThrowingContinuation { continuation in
            let resumeLock = NSLock()
            var resumed = false
            func resumeOnce(_ result: Result<[TranscriptWord], Error>) {
                resumeLock.lock()
                guard !resumed else {
                    resumeLock.unlock()
                    return
                }
                resumed = true
                resumeLock.unlock()
                continuation.resume(with: result)
            }

            let task = recognizer.recognitionTask(with: request) { result, error in
                if let error {
                    resumeOnce(.failure(error))
                    return
                }
                guard let result, result.isFinal else { return }
                var words: [TranscriptWord] = []
                for segment in result.bestTranscription.segments {
                    let text = segment.substring.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    words.append(TranscriptWord(
                        word: text,
                        start: max(0, segment.timestamp),
                        end: max(segment.timestamp + 0.04, segment.timestamp + segment.duration),
                        confidence: Double(segment.confidence)
                    ))
                }
                resumeOnce(.success(words))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                task.cancel()
                resumeOnce(.failure(TranscriptionError.failed("Speech transcription timed out.")))
            }
        }
    }

    private static func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}

enum CaptionEngine {
    static func captions(from words: [TranscriptWord], duration: Double) -> [CaptionSegment] {
        guard !words.isEmpty else { return [] }
        var captions: [CaptionSegment] = []
        var current: [TranscriptWord] = []

        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.word).joined(separator: " ")
            captions.append(CaptionSegment(start: first.start, end: min(duration, max(last.end, first.start + 0.7)), text: text))
            current = []
        }

        for word in words.sorted(by: { $0.start < $1.start }) {
            if let first = current.first,
               current.count >= 7 || word.start - first.start > 2.6 {
                flush()
            }
            current.append(word)
            if word.word.hasSuffix(".") || word.word.hasSuffix("!") || word.word.hasSuffix("?") {
                flush()
            }
        }
        flush()
        return captions
    }

    /// Groups source-time transcript words, then remaps the resulting caption
    /// ranges through the current non-destructive clip list. Silence removal,
    /// transcript cuts and speed changes therefore preserve caption/media
    /// synchronization instead of leaving captions at stale playback times.
    static func playbackCaptions(from words: [TranscriptWord], clips: [TimelineClip]) -> [CaptionSegment] {
        let sourceDuration = clips.map(\.sourceEnd).max() ?? TimelineMapper.duration(for: clips)
        let sourceCaptions = captions(from: words, duration: max(sourceDuration, TimelineMapper.duration(for: clips)))
        var output: [CaptionSegment] = []
        for caption in sourceCaptions {
            for clip in clips {
                let sourceStart = max(caption.start, clip.sourceStart)
                let sourceEnd = min(caption.end, clip.sourceEnd)
                guard sourceEnd > sourceStart,
                      let start = TimelineMapper.playbackTime(forSourceTime: sourceStart, clipID: clip.id, in: clips),
                      let end = TimelineMapper.playbackTime(forSourceTime: sourceEnd, clipID: clip.id, in: clips),
                      end > start else { continue }
                var mapped = caption
                mapped.id = UUID()
                mapped.start = start
                mapped.end = end
                output.append(mapped)
            }
        }
        return output.sorted { $0.start < $1.start }
    }
}
