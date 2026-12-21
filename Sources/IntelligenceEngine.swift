import Foundation
import AVFoundation
@preconcurrency import Vision
import CoreGraphics

enum SensitiveKind: String, Hashable, Codable, Sendable {
    case email
    case paymentCard
    case apiKey
    case phone
    case customPhrase
    case face
}

struct SensitiveDetection: Hashable, Codable, Sendable {
    var kind: SensitiveKind
    var text: String
    var time: Double
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

enum IntelligenceEngine {
    static func scanSensitiveData(url: URL, duration: Double, customPhrases: [String] = [], includeFaces: Bool = true, sampleInterval: Double = 1.5) async throws -> [SensitiveDetection] {
        guard duration > 0 else { return [] }
        let sampleCount = max(1, Int(ceil(duration / max(0.000001, sampleInterval))))
        var detections: [SensitiveDetection] = []
        var sampleIndex = 0
        // Frame decoding and Vision OCR are independent per sample. Small fixed
        // batches use available media/Neural Engine capacity without exposing
        // the UI process to an unbounded decode storm on multi-hour recordings.
        while sampleIndex < sampleCount {
            let batchEnd = min(sampleCount, sampleIndex + 3)
            let batchTimes = (sampleIndex..<batchEnd).map { Double($0) * sampleInterval }
            let batchDetections = await withTaskGroup(of: [SensitiveDetection].self) { group in
                for time in batchTimes {
                    group.addTask {
                        return autoreleasepool {
                            let asset = AVURLAsset(url: url)
                            let generator = AVAssetImageGenerator(asset: asset)
                            generator.appliesPreferredTrackTransform = true
                            generator.requestedTimeToleranceBefore = .zero
                            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.15, preferredTimescale: 600)
                            generator.maximumSize = CGSize(width: 1600, height: 1600)
                            guard let image = try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil) else { return [] }
                            return scan(image: image, at: time, customPhrases: customPhrases, includeFaces: includeFaces)
                        }
                    }
                }
                var output: [SensitiveDetection] = []
                for await result in group {
                    output.append(contentsOf: result)
                }
                return output
            }
            detections.append(contentsOf: batchDetections)
            sampleIndex = batchEnd
        }
        return merge(detections)
    }

    static func searchScreenText(url: URL, duration: Double, query: String, sampleInterval: Double = 1.0) async throws -> [ScreenTextMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, duration > 0 else { return [] }
        let sampleCount = max(1, Int(ceil(duration / max(0.000001, sampleInterval))))
        var matches: [ScreenTextMatch] = []
        var sampleIndex = 0
        while sampleIndex < sampleCount {
            let batchEnd = min(sampleCount, sampleIndex + 3)
            let batchTimes = (sampleIndex..<batchEnd).map { Double($0) * sampleInterval }
            let batchMatches = await withTaskGroup(of: [ScreenTextMatch].self) { group in
                for time in batchTimes {
                    group.addTask {
                        return autoreleasepool {
                            let asset = AVURLAsset(url: url)
                            let generator = AVAssetImageGenerator(asset: asset)
                            generator.appliesPreferredTrackTransform = true
                            generator.requestedTimeToleranceBefore = .zero
                            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
                            generator.maximumSize = CGSize(width: 1400, height: 1400)
                            guard let image = try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil) else { return [] }
                            return textObservations(in: image, at: time).compactMap { observation, text in
                                guard text.localizedCaseInsensitiveContains(trimmed) else { return nil }
                                return ScreenTextMatch(
                                    time: time,
                                    text: text,
                                    x: observation.boundingBox.minX,
                                    y: 1 - observation.boundingBox.maxY,
                                    width: observation.boundingBox.width,
                                    height: observation.boundingBox.height
                                )
                            }
                        }
                    }
                }
                var output: [ScreenTextMatch] = []
                for await result in group {
                    output.append(contentsOf: result)
                }
                return output
            }
            matches.append(contentsOf: batchMatches)
            sampleIndex = batchEnd
        }
        var unique: [ScreenTextMatch] = []
        for match in matches.sorted(by: { $0.time < $1.time }) {
            if !unique.contains(where: { $0.text == match.text && abs($0.time - match.time) < 1.5 }) {
                unique.append(match)
            }
        }
        return unique
    }

    static func readScreenText(url: URL, at time: Double) async throws -> [ScreenTextMatch] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        let image = try generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil)
        return textObservations(in: image, at: time).map { observation, text in
            ScreenTextMatch(
                time: time,
                text: text,
                x: observation.boundingBox.minX,
                y: 1 - observation.boundingBox.maxY,
                width: observation.boundingBox.width,
                height: observation.boundingBox.height
            )
        }
    }

    private static func scan(image: CGImage, at time: Double, customPhrases: [String], includeFaces: Bool) -> [SensitiveDetection] {
        var detections: [SensitiveDetection] = []
        for (observation, text) in textObservations(in: image, at: time) {
            for kind in kinds(in: text, customPhrases: customPhrases) {
                detections.append(SensitiveDetection(
                    kind: kind,
                    text: text,
                    time: time,
                    x: max(0, observation.boundingBox.minX - 0.01),
                    y: max(0, 1 - observation.boundingBox.maxY - 0.015),
                    width: min(1, observation.boundingBox.width + 0.02),
                    height: min(1, observation.boundingBox.height + 0.03)
                ))
            }
        }

        if includeFaces {
            let request = VNDetectFaceRectanglesRequest()
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            try? handler.perform([request])
            for face in request.results ?? [] {
                detections.append(SensitiveDetection(
                    kind: .face,
                    text: "face",
                    time: time,
                    x: max(0, face.boundingBox.minX - 0.025),
                    y: max(0, 1 - face.boundingBox.maxY - 0.025),
                    width: min(1, face.boundingBox.width + 0.05),
                    height: min(1, face.boundingBox.height + 0.05)
                ))
            }
        }
        return detections
    }

    private static func textObservations(in image: CGImage, at time: Double) -> [(VNRecognizedTextObservation, String)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.minimumTextHeight = 0.012
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try? handler.perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return (observation, text)
        }
    }

    private static func kinds(in text: String, customPhrases: [String]) -> [SensitiveKind] {
        var result: [SensitiveKind] = []
        if matches(#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, in: text) { result.append(.email) }
        let isPaymentCard = matches(#"(?:\d[ -]?){13,19}"#, in: text)
        if isPaymentCard { result.append(.paymentCard) }
        if matches(#"(?:sk|pk|api|key|token|secret|bearer|AKIA|AIza|ghp|xox[baprs])[-_A-Za-z0-9]{12,}"#, in: text, caseSensitive: false) { result.append(.apiKey) }
        if !isPaymentCard, matches(#"\+?\d[\d ().-]{8,}\d"#, in: text) { result.append(.phone) }
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        for phrase in customPhrases where !phrase.isEmpty {
            if folded.contains(phrase.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)) {
                result.append(.customPhrase)
            }
        }
        return Array(Set(result))
    }

    private static func matches(_ pattern: String, in text: String, caseSensitive: Bool = false) -> Bool {
        (try? NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive]))?
            .firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func merge(_ detections: [SensitiveDetection]) -> [SensitiveDetection] {
        var output: [SensitiveDetection] = []
        for detection in detections.sorted(by: { $0.time < $1.time }) {
            if let index = output.lastIndex(where: {
                $0.kind == detection.kind &&
                abs($0.x - detection.x) < 0.035 &&
                abs($0.y - detection.y) < 0.035 &&
                detection.time - $0.time < 3.2
            }) {
                output[index].time = min(output[index].time, detection.time)
                output[index].width = max(output[index].width, detection.width)
                output[index].height = max(output[index].height, detection.height)
            } else {
                output.append(detection)
            }
        }
        return output
    }

    static func masks(from detections: [SensitiveDetection], duration: Double) -> [MaskSegment] {
        detections.map { detection in
            MaskSegment(
                start: max(0, detection.time - 1.2),
                end: min(duration, detection.time + 1.8),
                x: detection.x,
                y: detection.y,
                width: detection.width,
                height: detection.height,
                kind: detection.kind == .face ? .pixelate : .blur,
                strength: detection.kind == .face ? 18 : 24
            )
        }
    }
}
