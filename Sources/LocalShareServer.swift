import Foundation
import Network

final class LocalShareServer {
    static let shared = LocalShareServer()

    private let queue = DispatchQueue(label: "openstudio.local-share")
    private var listener: NWListener?
    private var sharedFiles: [String: URL] = [:]
    private var port = 0
    private let lock = NSLock()

    func share(url: URL) throws -> URL {
        try startIfNeeded()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        lock.lock()
        let currentPort = port
        sharedFiles[token] = url
        lock.unlock()
        guard currentPort > 0 else { throw StudioError.exportFailed("The local sharing server could not start.") }
        let host = localIPAddress() ?? "127.0.0.1"
        let filename = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "video"
        guard let shareURL = URL(string: "http://\(host):\(currentPort)/\(token)/\(filename)") else {
            throw StudioError.exportFailed("Could not create the local share link.")
        }
        return shareURL
    }

    private func startIfNeeded() throws {
        guard listener == nil else { return }
        let listener = try NWListener(using: .tcp, on: .any)
        let semaphore = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                self.lock.lock()
                self.port = Int(listener.port?.rawValue ?? 0)
                self.lock.unlock()
                semaphore.signal()
            } else if case .failed = state {
                semaphore.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection: connection)
        }
        listener.start(queue: queue)
        self.listener = listener
        _ = semaphore.wait(timeout: .now() + 2)
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
            guard let self else {
                connection.cancel()
                return
            }
            guard error == nil, let data, let request = String(data: data, encoding: .utf8) else {
                self.sendError(connection: connection, status: "400 Bad Request")
                return
            }
            let line = request.components(separatedBy: .newlines).first ?? ""
            let parts = line.components(separatedBy: " ")
            guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else {
                self.sendError(connection: connection, status: "405 Method Not Allowed")
                return
            }
            let components = parts[1].split(separator: "/").map(String.init)
            self.lock.lock()
            let fileURL = components.count >= 1 ? self.sharedFiles[components[0]] : nil
            self.lock.unlock()
            guard components.count >= 2,
                  let fileURL,
                  FileManager.default.fileExists(atPath: fileURL.path) else {
                self.sendError(connection: connection, status: "404 Not Found")
                return
            }
            self.sendFile(fileURL, connection: connection, headOnly: parts[0] == "HEAD")
        }
    }

    private func sendError(connection: NWConnection, status: String) {
        let body = Data(status.utf8)
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var data = Data(response.utf8)
        data.append(body)
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    private func sendFile(_ url: URL, connection: NWConnection, headOnly: Bool) {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        let headers = "HTTP/1.1 200 OK\r\nContent-Type: \(mimeType(for: url))\r\nContent-Length: \(size)\r\nAccept-Ranges: none\r\nContent-Disposition: inline; filename=\"\(url.lastPathComponent.replacingOccurrences(of: "\"", with: ""))\"\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(headers.utf8), completion: .contentProcessed { [weak self] _ in
            guard let self else {
                connection.cancel()
                return
            }
            if headOnly {
                connection.cancel()
            } else {
                self.sendBody(url: url, connection: connection)
            }
        })
    }

    private func sendBody(url: URL, connection: NWConnection) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            connection.cancel()
            return
        }
        func sendChunk() {
            autoreleasepool {
                let data = handle.readData(ofLength: 1024 * 1024)
                if data.isEmpty {
                    try? handle.close()
                    connection.cancel()
                    return
                }
                connection.send(content: data, completion: .contentProcessed { _ in
                    sendChunk()
                })
            }
        }
        sendChunk()
    }

    private func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        case "gif": return "image/gif"
        case "png": return "image/png"
        case "zip": return "application/zip"
        case "srt": return "application/x-subrip"
        default: return "application/octet-stream"
        }
    }

    private func localIPAddress() -> String? {
        var result: String?
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return nil }
        defer { freeifaddrs(interfaces) }
        var current = interfaces
        while let interface = current {
            let flags = Int32(interface.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_LOOPBACK) == 0
            if isUp, let address = interface.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    result = String(cString: host)
                    break
                }
            }
            current = interface.pointee.ifa_next
        }
        return result
    }
}
