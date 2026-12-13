import Foundation

enum RemoteShareClient {
    static func configuredServerURL(override: String? = nil) -> URL? {
        let configured = ProcessInfo.processInfo.environment["OPENSTUDIO_SHARE_SERVER"] ?? UserDefaults.standard.string(forKey: "shareServerURL")
        let raw = override?.isEmpty == false ? override : configured
        guard let raw, !raw.isEmpty, var components = URLComponents(string: raw) else { return nil }
        if components.scheme == nil {
            components.scheme = "http"
        }
        return components.url
    }

    static func configuredToken(override: String? = nil) -> String? {
        let configured = ProcessInfo.processInfo.environment["OPENSTUDIO_SHARE_TOKEN"] ?? KeychainStore.secret(account: "shareServerToken")
        let raw = override?.isEmpty == false ? override : configured
        return raw?.isEmpty == false ? raw : nil
    }

    static func share(file url: URL, serverOverride: String? = nil, tokenOverride: String? = nil) async throws -> URL? {
        guard let server = configuredServerURL(override: serverOverride) else { return nil }
        let endpoint = server.appendingPathComponent("upload").appendingPathComponent(url.lastPathComponent)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.timeoutInterval = 180
        if let token = configuredToken(override: tokenOverride) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.upload(for: request, fromFile: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StudioError.exportFailed("Remote share upload failed.")
        }
        guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let link = payload["url"] as? String,
              let sharedURL = URL(string: link) else {
            throw StudioError.exportFailed("Remote share server returned an invalid response.")
        }
        return sharedURL
    }

    static func uploadPresets(serverOverride: String? = nil, tokenOverride: String? = nil) async throws -> Int? {
        guard let server = configuredServerURL(override: serverOverride) else { return nil }
        let presets = try PresetStore.load()
        let data = try JSONEncoder().encode(presets)
        var request = URLRequest(url: server.appendingPathComponent("api/presets"))
        request.httpMethod = "PUT"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token = configuredToken(override: tokenOverride) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = data
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StudioError.exportFailed("Remote preset upload failed.")
        }
        return presets.count
    }

    static func downloadPresets(serverOverride: String? = nil, tokenOverride: String? = nil) async throws -> Int? {
        guard let server = configuredServerURL(override: serverOverride) else { return nil }
        var request = URLRequest(url: server.appendingPathComponent("api/presets"))
        request.timeoutInterval = 60
        if let token = configuredToken(override: tokenOverride) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw StudioError.exportFailed("Remote preset download failed.")
        }
        let remote = try JSONDecoder().decode([String: ProjectSettings].self, from: data)
        var local = try PresetStore.load()
        for (name, preset) in remote { local[name] = preset }
        try PresetStore.save(local)
        return remote.count
    }
}
