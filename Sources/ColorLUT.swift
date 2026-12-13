import CoreImage
import Foundation

enum ColorLUT {
    private static var cache: [String: CIFilter?] = [:]

    static func apply(to image: CIImage, path: String?) -> CIImage {
        guard let path, !path.isEmpty else { return image }
        guard let filter = filter(for: path) else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        return filter.outputImage ?? image
    }

    private static func filter(for path: String) -> CIFilter? {
        if let cached = cache[path] { return cached }
        let parsed = loadCube(path: path)
        cache[path] = parsed
        return parsed
    }

    private static func loadCube(path: String) -> CIFilter? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var size = 0
        var rows: [[Float]] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if parts.count >= 2, parts[0].uppercased() == "LUT_3D_SIZE", let parsed = Int(parts[1]) {
                size = parsed
                continue
            }
            if parts.count >= 3,
               let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]),
               r <= 1.0, g <= 1.0, b <= 1.0 {
                rows.append([r, g, b, 1])
            }
        }
        guard size >= 2, rows.count >= size * size * size else { return nil }
        var data = Data()
        data.reserveCapacity(size * size * size * 4 * MemoryLayout<Float>.size)
        for row in rows.prefix(size * size * size) {
            for value in row {
                var copy = value
                data.append(Data(bytes: &copy, count: MemoryLayout<Float>.size))
            }
        }
        return CIFilter(name: "CIColorCube", parameters: [
            "inputCubeDimension": size,
            "inputCubeData": data
        ])
    }
}
