import Foundation
import AVFoundation
import CoreImage

enum ProjectStore {
    static func save(document: ProjectDocument, to packageURL: URL) throws {
        var packaged = document
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        let mediaDirectory = packageURL.appendingPathComponent("media", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)

        var copiedPaths: [String: String] = [:]
        func packagePath(for sourcePath: String) throws -> String {
            if sourcePath.hasPrefix("media/") { return sourcePath }
            if let existing = copiedPaths[sourcePath] { return existing }
            let source = URL(fileURLWithPath: sourcePath)
            guard FileManager.default.fileExists(atPath: source.path) else { return sourcePath }
            var name = source.lastPathComponent
            let initialDestination = mediaDirectory.appendingPathComponent(name)
            if source.standardizedFileURL != initialDestination.standardizedFileURL,
               FileManager.default.fileExists(atPath: initialDestination.path),
               !filesAreEqual(source, initialDestination) {
                name = "\(UUID().uuidString)-\(name)"
            }
            let destination = mediaDirectory.appendingPathComponent(name)
            if source.standardizedFileURL != destination.standardizedFileURL,
               !filesAreEqual(source, destination) {
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: source, to: destination)
            }
            let relative = "media/\(name)"
            copiedPaths[sourcePath] = relative
            return relative
        }

        func filesAreEqual(_ first: URL, _ second: URL) -> Bool {
            guard FileManager.default.fileExists(atPath: second.path),
                  let firstSize = (try? FileManager.default.attributesOfItem(atPath: first.path)[.size] as? NSNumber)?.int64Value,
                  let secondSize = (try? FileManager.default.attributesOfItem(atPath: second.path)[.size] as? NSNumber)?.int64Value,
                  firstSize == secondSize,
                  let firstHandle = try? FileHandle(forReadingFrom: first),
                  let secondHandle = try? FileHandle(forReadingFrom: second) else { return false }
            defer {
                try? firstHandle.close()
                try? secondHandle.close()
            }
            while true {
                let firstData = firstHandle.readData(ofLength: 1024 * 1024)
                let secondData = secondHandle.readData(ofLength: 1024 * 1024)
                if firstData != secondData { return false }
                if firstData.isEmpty { return true }
            }
        }

        if let mediaPath = packaged.mediaPath {
            packaged.mediaPath = try packagePath(for: mediaPath)
        }
        for index in packaged.clips.indices {
            packaged.clips[index].mediaPath = try packagePath(for: packaged.clips[index].mediaPath)
        }
        for index in packaged.audioSegments.indices {
            packaged.audioSegments[index].mediaPath = try packagePath(for: packaged.audioSegments[index].mediaPath)
        }
        if let backgroundImagePath = packaged.settings.backgroundImagePath, !backgroundImagePath.isEmpty {
            packaged.settings.backgroundImagePath = try packagePath(for: backgroundImagePath)
        } else {
            packaged.settings.backgroundImagePath = nil
        }
        if let colorLUTPath = packaged.settings.colorLUTPath, !colorLUTPath.isEmpty {
            packaged.settings.colorLUTPath = try packagePath(for: colorLUTPath)
        } else {
            packaged.settings.colorLUTPath = nil
        }
        if !packaged.settings.cursorCustomImagePath.isEmpty {
            packaged.settings.cursorCustomImagePath = try packagePath(for: packaged.settings.cursorCustomImagePath)
        }
        if !packaged.settings.clickSoundCustomPath.isEmpty {
            packaged.settings.clickSoundCustomPath = try packagePath(for: packaged.settings.clickSoundCustomPath)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Project JSON is the recovery-critical index for the whole package.
        // Atomic replacement prevents a crash/power loss during save from
        // truncating an otherwise valid project.
        try encoder.encode(packaged).write(to: packageURL.appendingPathComponent("project.json"), options: [.atomic])
        writePackageMetadata(document: packaged, packageURL: packageURL)
    }

    /// Project saving is intentionally synchronous for callers. The modern
    /// image-generation API is asynchronous, so the optional package thumbnail
    /// is bridged on a detached task; failure simply omits that metadata image.
    private static func blockingRun<T>(_ operation: @escaping () async throws -> T) throws -> T {
        let semaphore = DispatchSemaphore(value: 0)
        var outcome: Result<T, Error>!
        Task.detached(priority: .utility) {
            do {
                outcome = .success(try await operation())
            } catch {
                outcome = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        return try outcome.get()
    }

    private static func writePackageMetadata(document: ProjectDocument, packageURL: URL) {
        let duration = TimelineMapper.duration(for: document.clips)
        let metadata: [String: Any] = [
            "format": "openstudio-project",
            "version": document.version,
            "createdAt": ISO8601DateFormatter().string(from: Date()),
            "duration": duration,
            "clipCount": document.clips.count,
            "audioSegmentCount": document.audioSegments.count,
            "transcriptWordCount": document.transcript.count,
            "interactionEventCount": document.interactionEvents.count
        ]
        if let data = try? JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: packageURL.appendingPathComponent("metadata.json"), options: [.atomic])
        }
        if !document.interactionEvents.isEmpty,
           let data = try? JSONEncoder().encode(document.interactionEvents) {
            try? data.write(to: packageURL.appendingPathComponent("interactions.json"), options: [.atomic])
        }
        guard let relativeMedia = document.clips.first?.mediaPath ?? document.mediaPath else { return }
        let mediaURL = relativeMedia.hasPrefix("/") ? URL(fileURLWithPath: relativeMedia) : packageURL.appendingPathComponent(relativeMedia)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: mediaURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 540)
        guard let image = try? blockingRun({ try await generator.cgImage(at: .zero) }) else { return }
        let ciImage = CIImage(cgImage: image)
        let context = CIContext()
        try? context.writePNGRepresentation(of: ciImage, to: packageURL.appendingPathComponent("thumbnail.png"), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    static func load(from url: URL) throws -> ProjectDocument {
        let projectURL: URL
        let baseURL: URL
        if url.pathExtension == "openstudio" || url.hasDirectoryPath {
            projectURL = url.appendingPathComponent("project.json")
            baseURL = url
        } else {
            projectURL = url
            baseURL = url.deletingLastPathComponent()
        }
        var document = try JSONDecoder().decode(ProjectDocument.self, from: Data(contentsOf: projectURL))
        document = resolve(document, relativeTo: baseURL)
        return document
    }

    private static func resolve(_ document: ProjectDocument, relativeTo baseURL: URL) -> ProjectDocument {
        var resolved = document
        func absolute(_ path: String) -> String {
            if path.hasPrefix("/") { return path }
            return baseURL.appendingPathComponent(path).standardizedFileURL.path
        }
        if let mediaPath = resolved.mediaPath {
            resolved.mediaPath = absolute(mediaPath)
        }
        for index in resolved.clips.indices {
            resolved.clips[index].mediaPath = absolute(resolved.clips[index].mediaPath)
        }
        for index in resolved.audioSegments.indices {
            resolved.audioSegments[index].mediaPath = absolute(resolved.audioSegments[index].mediaPath)
        }
        if let backgroundImagePath = resolved.settings.backgroundImagePath, !backgroundImagePath.isEmpty {
            resolved.settings.backgroundImagePath = absolute(backgroundImagePath)
        } else {
            resolved.settings.backgroundImagePath = nil
        }
        if let colorLUTPath = resolved.settings.colorLUTPath, !colorLUTPath.isEmpty {
            resolved.settings.colorLUTPath = absolute(colorLUTPath)
        } else {
            resolved.settings.colorLUTPath = nil
        }
        if !resolved.settings.cursorCustomImagePath.isEmpty {
            resolved.settings.cursorCustomImagePath = absolute(resolved.settings.cursorCustomImagePath)
        }
        if !resolved.settings.clickSoundCustomPath.isEmpty {
            resolved.settings.clickSoundCustomPath = absolute(resolved.settings.clickSoundCustomPath)
        }
        return resolved
    }
}
