import Foundation

/// The metadata blocks at the start of a FLAC. Blocks and comments Kamiro doesn't change are
/// written back as they were.
struct FLACTags {
    private var blocks: [(type: UInt8, body: Data)] = []
    private var vendor = Data()
    private var comments: [Data] = []
    private let sound: Data

    private enum Block { static let padding: UInt8 = 1, comments: UInt8 = 4, picture: UInt8 = 6 }

    init(file: Data) throws {
        guard file.starts(with: Array("fLaC".utf8)) else { throw InfoError.unsupported }
        var at = file.startIndex + 4
        var isLast = false
        while !isLast {
            guard file.endIndex - at >= 4 else { throw InfoError.unsupported }
            isLast = file[at] & 0x80 != 0
            let size = Int(file[at + 1]) << 16 | Int(file[at + 2]) << 8 | Int(file[at + 3])
            guard file.endIndex - at - 4 >= size else { throw InfoError.unsupported }
            blocks.append((file[at] & 0x7F, Data(file[at + 4..<at + 4 + size])))
            at += 4 + size
        }
        sound = file[at...]
        guard let body = blocks.first(where: { $0.type == Block.comments })?.body else { return }
        var reader = Reader(body)
        vendor = try reader.take(reader.little())
        for _ in 0..<(try reader.little()) { comments.append(try reader.take(reader.little())) }
    }

    // MARK: Reading

    var info: SongInfo {
        SongInfo(title: value("TITLE"), artist: value("ARTIST"), album: value("ALBUM"), cover: picture)
    }

    private func value(_ key: String) -> String? {
        let values = comments.filter { Self.key($0) == key }.map { String(decoding: $0.dropFirst(key.utf8.count + 1), as: UTF8.self) }
            .filter { !$0.isEmpty }
        return values.isEmpty ? nil : values.joined(separator: ", ")
    }

    private static func key(_ comment: Data) -> String {
        String(decoding: comment.prefix { $0 != UInt8(ascii: "=") }, as: UTF8.self).uppercased()
    }

    /// The front cover, else the first picture.
    private var picture: Data? {
        let pictures = blocks.filter { $0.type == Block.picture }.compactMap { Self.pictureParts($0.body) }
        return (pictures.first { $0.type == 3 } ?? pictures.first)?.data
    }

    private static func pictureParts(_ body: Data) -> (type: Int, data: Data)? {
        var reader = Reader(body)
        guard let type = try? reader.big(), (try? reader.take(reader.big())) != nil, (try? reader.take(reader.big())) != nil,
              (try? reader.take(16)) != nil, let data = try? reader.take(reader.big()) else { return nil }
        return (type, data)
    }

    // MARK: Changing

    mutating func apply(_ edit: SongEdit) {
        for (key, value) in [("TITLE", edit.title), ("ARTIST", edit.artist), ("ALBUM", edit.album)] {
            guard let value else { continue }
            comments.removeAll { Self.key($0) == key }
            if !value.isEmpty { comments.append(Data("\(key)=\(value)".utf8)) }
        }
        switch edit.cover {
        case nil: break
        case .remove: blocks.removeAll { $0.type == Block.picture }
        case .set(let data):
            // Back covers and artist pictures stay; the front one and those of no named kind go.
            blocks.removeAll { $0.type == Block.picture && [0, 3].contains(Self.pictureParts($0.body)?.type ?? 0) }
            let mime = Data((data.isPNG ? "image/png" : "image/jpeg").utf8)
            // No description, and its size and depth left to the player to read.
            blocks.append((Block.picture, Self.big(3) + Self.big(mime.count) + mime + Data(count: 20) + Self.big(data.count) + data))
        }
    }

    func write(to url: URL) throws {
        var body = Self.little(vendor.count) + vendor + Self.little(comments.count)
        for comment in comments { body += Self.little(comment.count) + comment }
        var all = blocks.filter { $0.type != Block.padding && $0.type != Block.comments }
        // The stream's own description must stay first.
        all.insert((Block.comments, body), at: min(1, all.count))
        all.append((Block.padding, Data(count: 4096)))
        var head = Data("fLaC".utf8)
        for (index, block) in all.enumerated() {
            guard block.body.count < 1 << 24 else { throw InfoError.unsupported }
            head.append(block.type | (index == all.count - 1 ? 0x80 : 0))
            head += Self.big(block.body.count).suffix(3) + block.body
        }
        try Data.write([head, sound], to: url)
    }

    // MARK: Bytes

    private static func big(_ value: Int) -> Data { Data([24, 16, 8, 0].map { UInt8(value >> $0 & 0xFF) }) }
    private static func little(_ value: Int) -> Data { Data([0, 8, 16, 24].map { UInt8(value >> $0 & 0xFF) }) }

    private struct Reader {
        private var left: Data

        init(_ data: Data) { left = data }

        mutating func take(_ count: Int) throws -> Data {
            guard count <= left.count else { throw InfoError.unsupported }
            defer { left = left.dropFirst(count) }
            return Data(left.prefix(count))
        }

        mutating func big() throws -> Int { try take(4).reduce(0) { $0 << 8 | Int($1) } }
        mutating func little() throws -> Int { try take(4).reversed().reduce(0) { $0 << 8 | Int($1) } }
    }
}
