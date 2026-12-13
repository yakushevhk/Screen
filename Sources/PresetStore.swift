import Foundation

enum PresetStore {
    static var storeURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("OpenStudioNative", isDirectory: true)
            .appendingPathComponent("mcp-presets.json")
    }

    static func load() throws -> [String: ProjectSettings] {
        guard let url = storeURL, FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return [:] }
        return (try? JSONDecoder().decode([String: ProjectSettings].self, from: data)) ?? [:]
    }

    static func save(_ presets: [String: ProjectSettings]) throws {
        guard let url = storeURL else { throw StudioError.invalidProject("Preset storage is unavailable") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(presets).write(to: url)
    }
}
