import Foundation
import UniformTypeIdentifiers

/// A picture made ready to go inside a song.
public enum CoverPicture {
    /// The longest side of a cover made from a bigger picture.
    static let pixels = 1400
    static let bytes = 2_000_000

    /// The same from a picture that isn't in a file.
    public static func read(_ data: Data) -> Data? {
        let file = FileManager.default.temporaryDirectory.appending(path: "Kamiro-cover-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil else { return nil }
        return read(file)
    }

    /// The file itself when it's a JPEG or PNG of a reasonable size, else a JPEG made from it; nil when it can't be read.
    public static func read(_ url: URL) -> Data? {
        guard let image = try? Converter.picture(url, maxPixels: pixels) else { return nil }
        if let data = try? Data(contentsOf: url), data.count <= bytes, data.isPNG || data.starts(with: [0xFF, 0xD8, 0xFF]) { return data }
        let made = FileManager.default.temporaryDirectory.appending(path: "Kamiro-cover-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: made) }
        try? Converter.write([Converter.flattened(image)], type: .jpeg, to: made)
        return try? Data(contentsOf: made)
    }
}
