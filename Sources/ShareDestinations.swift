import Foundation

/// User-level direct-share destinations and executable upload plugins.
///
/// These settings intentionally live in Application Support rather than inside an
/// `.openstudio` project. Projects are meant to be portable and may be committed or
/// shared; upload endpoints and authentication material must not silently travel with
/// them. Bearer tokens are stored only in the macOS keychain under a destination-specific
/// account. Executable plugins are never installed by Open Studio: the user places a
/// trusted executable in the SharePlugins directory, and the app invokes it with the
/// exported file path as its only argument. A plugin should print the resulting HTTPS
/// URL (or a short status line) to stdout.
struct ShareDestination: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var url: String
    var fileField: String = "file"
    var responseURLPath: String = "url"
    var headers: [String: String] = [:]
    var enabled: Bool = true

    var keychainAccount: String {
        "shareDestination.\(id.uuidString)"
    }
}

struct DirectShareResult: Codable, Hashable {
    var destination: String
    var backend: String
    var url: String?
    var statusCode: Int?
    var message: String
}

enum ShareDestinationStore {
    static var storeURL: URL? {
        if let override = ProcessInfo.processInfo.environment["OPENSTUDIO_SHARE_DESTINATIONS"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenStudioNative", isDirectory: true)
            .appendingPathComponent("share-destinations.json")
    }

    static var pluginsDirectory: URL? {
        if let override = ProcessInfo.processInfo.environment["OPENSTUDIO_SHARE_PLUGINS"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenStudioNative", isDirectory: true)
            .appendingPathComponent("SharePlugins", isDirectory: true)
    }

    static func load() throws -> [ShareDestination] {
        guard let storeURL, FileManager.default.fileExists(atPath: storeURL.path) else { return [] }
        return try JSONDecoder().decode([ShareDestination].self, from: Data(contentsOf: storeURL))
    }

    static func save(_ destinations: [ShareDestination]) throws {
        guard let storeURL else { throw StudioError.exportFailed("Share destination storage is unavailable.") }
        try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(destinations).write(to: storeURL, options: .atomic)
    }

    static func upsert(_ destination: ShareDestination) throws -> ShareDestination {
        var destinations = (try? load()) ?? []
        if let index = destinations.firstIndex(where: { $0.id == destination.id }) {
            destinations[index] = destination
        } else {
            destinations.append(destination)
        }
        try save(destinations)
        return destination
    }

    static func remove(id: UUID) throws {
        var destinations = (try? load()) ?? []
        destinations.removeAll { $0.id == id }
        try save(destinations)
        KeychainStore.deleteSecret(account: "shareDestination.\(id.uuidString)")
    }

    static func executablePlugins() -> [URL] {
        guard let pluginsDirectory else { return [] }
        try? FileManager.default.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: pluginsDirectory, includingPropertiesForKeys: [.isExecutableKey, .isDirectoryKey])) ?? []
        return files.filter { url in
            guard !url.lastPathComponent.hasPrefix(".") else { return false }
            let values = try? url.resourceValues(forKeys: [.isExecutableKey, .isDirectoryKey])
            return values?.isExecutable == true && values?.isDirectory == false
        }.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }
}

enum DirectShareClient {
    static func upload(file fileURL: URL, destination: ShareDestination) async throws -> DirectShareResult {
        guard destination.enabled else { throw StudioError.exportFailed("Share destination is disabled.") }
        guard var components = URLComponents(string: destination.url) else {
            throw StudioError.exportFailed("Share destination URL is invalid.")
        }
        if components.scheme == nil { components.scheme = "https" }
        guard let endpoint = components.url, let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            throw StudioError.exportFailed("Share destination must use HTTP or HTTPS.")
        }

        let boundary = "OpenStudioBoundary-\(UUID().uuidString)"
        let multipartURL = try makeMultipartBody(file: fileURL, destination: destination, boundary: boundary)
        defer { try? FileManager.default.removeItem(at: multipartURL) }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let size = try? FileManager.default.attributesOfItem(atPath: multipartURL.path)[.size] as? NSNumber {
            request.setValue(size.stringValue, forHTTPHeaderField: "Content-Length")
        }
        for (name, value) in destination.headers where !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let token = KeychainStore.secret(account: destination.keychainAccount), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: multipartURL)
        guard let http = response as? HTTPURLResponse else {
            throw StudioError.exportFailed("Share destination returned an invalid response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String(data: data.prefix(500), encoding: .utf8) ?? http.description
            throw StudioError.exportFailed("Share destination returned HTTP \(http.statusCode): \(detail)")
        }

        var link: String?
        if let object = try? JSONSerialization.jsonObject(with: data) {
            if !destination.responseURLPath.isEmpty,
               let value = jsonValue(at: destination.responseURLPath, object: object) as? String {
                link = value
            }
            if link == nil, let dictionary = object as? [String: Any] {
                for key in ["url", "link", "shareURL", "shareUrl", "location"] {
                    if let value = dictionary[key] as? String { link = value; break }
                }
            }
        }
        if link == nil, let location = http.value(forHTTPHeaderField: "Location") {
            link = location
        }
        let text = String(data: data.prefix(240), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return DirectShareResult(
            destination: destination.name,
            backend: "webhook",
            url: link,
            statusCode: http.statusCode,
            message: link ?? (text?.isEmpty == false ? text! : "Upload accepted with HTTP \(http.statusCode)")
        )
    }

    static func runPlugin(_ plugin: URL, file fileURL: URL) throws -> DirectShareResult {
        let temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let stdoutURL = temporaryDirectory.appendingPathComponent("stdout.txt")
        let stderrURL = temporaryDirectory.appendingPathComponent("stderr.txt")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        defer {
            try? stdoutHandle.close()
            try? stderrHandle.close()
        }

        let process = Process()
        process.executableURL = plugin
        process.arguments = [fileURL.path]
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        try process.run()

        let semaphore = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            process.waitUntilExit()
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + 180) == .timedOut {
            process.terminate()
            throw StudioError.exportFailed("Share plugin timed out after 180 seconds.")
        }
        try? stdoutHandle.synchronize()
        try? stderrHandle.synchronize()
        let output = (try? String(contentsOf: stdoutURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errorOutput = (try? String(contentsOf: stderrURL, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard process.terminationStatus == 0 else {
            throw StudioError.exportFailed("Share plugin failed with exit \(process.terminationStatus): \(errorOutput.isEmpty ? output : errorOutput)")
        }
        let firstLine = output.split(whereSeparator: \.isNewline).map(String.init).first ?? ""
        let link = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("http://") || $0.hasPrefix("https://") }
        return DirectShareResult(
            destination: plugin.deletingPathExtension().lastPathComponent,
            backend: "executable-plugin",
            url: link,
            statusCode: Int(process.terminationStatus),
            message: link ?? (firstLine.isEmpty ? "Plugin completed successfully." : firstLine)
        )
    }

    private static func makeMultipartBody(file fileURL: URL, destination: ShareDestination, boundary: String) throws -> URL {
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("openstudio-upload-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let writer = try FileHandle(forWritingTo: output)
        defer { try? writer.close() }
        func write(_ string: String) throws {
            try writer.write(contentsOf: Data(string.utf8))
        }
        let safeField = destination.fileField.replacingOccurrences(of: "\"", with: "")
        let safeName = fileURL.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"filename\"\r\n\r\n\(fileURL.lastPathComponent)\r\n")
        try write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(safeField)\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        let reader = try FileHandle(forReadingFrom: fileURL)
        defer { try? reader.close() }
        while true {
            let chunk = try reader.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            try writer.write(contentsOf: chunk)
        }
        try write("\r\n--\(boundary)--\r\n")
        return output
    }

    private static func jsonValue(at path: String, object: Any) -> Any? {
        var current: Any? = object
        for component in path.split(separator: ".").map(String.init) where !component.isEmpty {
            guard let dictionary = current as? [String: Any] else { return nil }
            current = dictionary[component]
        }
        return current
    }
}
