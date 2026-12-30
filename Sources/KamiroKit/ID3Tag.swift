import Foundation

/// The ID3v2 tag at the start of an MP3 (2.2, 2.3 or 2.4). Frames Kamiro doesn't change are written
/// back byte for byte in the version they came in; anything it can't follow is refused, never dropped.
struct ID3Tag {
    struct Frame {
        var id: String
        var flags: [UInt8] = [0, 0]
        var body: [UInt8]
    }

    /// 2.3 for a song with no tag: every player reads it.
    private(set) var version: UInt8 = 3
    private(set) var frames: [Frame] = []
    /// The file after the tag.
    private let sound: Data

    private var names: (title: String, artist: String, album: String, picture: String) {
        version == 2 ? ("TT2", "TP1", "TAL", "PIC") : ("TIT2", "TPE1", "TALB", "APIC")
    }

    init(file: Data) throws {
        let head = [UInt8](file.prefix(10))
        guard head.count == 10 else { throw InfoError.unsupported }
        guard head.starts(with: Array("ID3".utf8)) else {
            // Straight to the sound: an MPEG frame starts with eleven bits set.
            guard head[0] == 0xFF, head[1] & 0xE0 == 0xE0 else { throw InfoError.unsupported }
            sound = file
            return
        }
        version = head[3]
        let flags = head[5]
        guard (2...4).contains(version), let size = Self.synchsafe(head[6...9]), file.count >= 10 + size,
              !(version == 2 && flags & 0x40 != 0) else { throw InfoError.unsupported }
        var bytes = [UInt8](file.dropFirst(10).prefix(size))
        let footer = version == 4 && flags & 0x10 != 0 ? 10 : 0
        sound = file.dropFirst(10 + size + footer)
        // 2.4 marks each frame instead, and those are kept as they are.
        if flags & 0x80 != 0, version < 4 { bytes = Self.resynchronized(bytes) }
        var start = 0
        if flags & 0x40 != 0 {
            guard bytes.count >= 4 else { throw InfoError.unsupported }
            if version == 3 {
                start = 4 + Self.plain(bytes[0..<4])
            } else {
                guard let length = Self.synchsafe(bytes[0..<4]) else { throw InfoError.unsupported }
                start = length
            }
        }
        frames = try Self.frames(in: bytes, from: start, version: version)
    }

    private static func frames(in bytes: [UInt8], from start: Int, version: UInt8) throws -> [Frame] {
        let idLength = version == 2 ? 3 : 4, header = version == 2 ? 6 : 10
        func isFrameOrEnd(_ at: Int) -> Bool {
            if at == bytes.count { return true }
            guard at < bytes.count else { return false }
            if bytes[at] == 0 { return true }
            return at + header <= bytes.count && bytes[at..<at + idLength].allSatisfy(isIDByte)
        }
        var frames: [Frame] = []
        var at = start
        while at + header <= bytes.count, bytes[at] != 0 {
            guard bytes[at..<at + idLength].allSatisfy(isIDByte) else { throw InfoError.unsupported }
            let field = bytes[at + idLength..<at + (version == 2 ? 6 : 8)]
            var size = plain(field)
            // Old iTunes wrote 2.4 sizes the 2.3 way: take the reading that lands on the next frame.
            if version == 4, let safe = synchsafe(field), isFrameOrEnd(at + header + safe) || !isFrameOrEnd(at + header + size) { size = safe }
            guard at + header + size <= bytes.count else { throw InfoError.unsupported }
            frames.append(Frame(id: String(decoding: bytes[at..<at + idLength], as: UTF8.self),
                                flags: version == 2 ? [0, 0] : Array(bytes[at + 8..<at + 10]),
                                body: Array(bytes[at + header..<at + header + size])))
            at += header + size
        }
        return frames
    }

    // MARK: Reading

    var info: SongInfo {
        let names = names
        return SongInfo(title: text(names.title), artist: text(names.artist), album: text(names.album), cover: picture)
    }

    private func text(_ id: String) -> String? {
        guard let body = frames.first(where: { $0.id == id }).flatMap(content), let encoding = body.first else { return nil }
        let text = Self.decode(body.dropFirst(), encoding)
        // 2.4 separates several values with a zero.
        let values = text?.split(separator: "\0").map(String.init) ?? []
        return values.isEmpty ? nil : values.joined(separator: ", ")
    }

    /// The front cover, else the first picture.
    private var picture: Data? {
        let pictures = frames.filter { $0.id == names.picture }.compactMap(pictureParts)
        return (pictures.first { $0.type == 3 } ?? pictures.first)?.data
    }

    private func pictureParts(_ frame: Frame) -> (type: UInt8, data: Data)? {
        guard let body = content(frame), let encoding = body.first else { return nil }
        var at = 1
        if version == 2 {
            at += 3
        } else {
            guard let end = body[at...].firstIndex(of: 0) else { return nil }
            at = end + 1
        }
        guard at < body.count else { return nil }
        let type = body[at]
        at += 1
        // The description ends with one zero, or two in UTF-16.
        let step = encoding == 1 || encoding == 2 ? 2 : 1
        while at + step <= body.count, body[at..<at + step].contains(where: { $0 != 0 }) { at += step }
        at += step
        return at < body.count ? (type, Data(body[at...])) : nil
    }

    /// A frame's content without the 2.4 extras; nil when it's compressed or encrypted.
    private func content(_ frame: Frame) -> [UInt8]? {
        if version == 3, frame.flags[1] & 0xE0 != 0 { return nil }
        guard version == 4 else { return frame.body }
        if frame.flags[1] & 0x4C != 0 { return nil }
        var body = frame.body
        if frame.flags[1] & 0x01 != 0 { body = Array(body.dropFirst(4)) }
        return frame.flags[1] & 0x02 != 0 ? Self.resynchronized(body) : body
    }

    // MARK: Changing

    mutating func apply(_ edit: SongEdit) {
        let names = names
        for (id, value) in [(names.title, edit.title), (names.artist, edit.artist), (names.album, edit.album)] {
            guard let value else { continue }
            let at = frames.firstIndex { $0.id == id } ?? frames.endIndex
            frames.removeAll { $0.id == id }
            if !value.isEmpty { frames.insert(Frame(id: id, body: encode(value)), at: min(at, frames.count)) }
        }
        switch edit.cover {
        case nil: break
        case .remove: frames.removeAll { $0.id == names.picture }
        case .set(let data):
            // Back covers and artist pictures stay; the front one and those of no named kind go.
            frames = frames.filter { $0.id != names.picture || ![0, 3].contains(pictureParts($0)?.type ?? 0) }
            let kind = version == 2 ? Array((data.isPNG ? "PNG" : "JPG").utf8) : Array((data.isPNG ? "image/png" : "image/jpeg").utf8) + [0]
            frames.append(Frame(id: names.picture, body: [0] + kind + [3, 0] + data))
        }
    }

    func write(to url: URL, edit: SongEdit) throws {
        var body: [UInt8] = []
        for frame in frames {
            let size = frame.body.count
            body += Array(frame.id.utf8)
            switch version {
            case 2:
                guard size < 1 << 24 else { throw InfoError.unsupported }
                body += [UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
            case 3: body += [24, 16, 8, 0].map { UInt8(size >> $0 & 0xFF) } + frame.flags
            default: body += Self.synchsafe(size) + frame.flags
            }
            body += frame.body
        }
        body += [UInt8](repeating: 0, count: 1024)
        guard body.count < 1 << 28 else { throw InfoError.unsupported }
        let head = Array("ID3".utf8) + [version, 0, 0] + Self.synchsafe(body.count)
        let (kept, old) = splitOldTag(edit)
        try Data.write([Data(head + body), kept, old], to: url)
    }

    /// The 128-byte tag some songs also end with, given the same words so no player shows the old ones.
    private func splitOldTag(_ edit: SongEdit) -> (sound: Data, tag: Data) {
        var tag = [UInt8](sound.suffix(128))
        guard tag.count == 128, tag.starts(with: Array("TAG".utf8)) else { return (sound, Data()) }
        for (value, start) in [(edit.title, 3), (edit.artist, 33), (edit.album, 63)] {
            guard let value else { continue }
            let bytes = [UInt8](value.data(using: .isoLatin1, allowLossyConversion: true) ?? Data()).prefix(30)
            tag.replaceSubrange(start..<start + 30, with: bytes + [UInt8](repeating: 0, count: 30 - bytes.count))
        }
        return (sound.dropLast(128), Data(tag))
    }

    // MARK: Bytes

    private func encode(_ text: String) -> [UInt8] {
        if version == 4 { return [3] + Array(text.utf8) }
        if text.allSatisfy(\.isASCII) { return [0] + Array(text.utf8) }
        return [1, 0xFF, 0xFE] + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
    }

    private static func decode(_ bytes: ArraySlice<UInt8>, _ encoding: UInt8) -> String? {
        let kind: String.Encoding? = switch encoding {
        case 0: .isoLatin1
        case 1: .utf16
        case 2: .utf16BigEndian
        case 3: .utf8
        default: nil
        }
        return kind.flatMap { String(bytes: bytes, encoding: $0) }
    }

    private static func isIDByte(_ byte: UInt8) -> Bool { (0x41...0x5A).contains(byte) || (0x30...0x39).contains(byte) }

    private static func plain(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }

    /// Seven bits a byte; nil when a byte uses the eighth.
    private static func synchsafe(_ bytes: ArraySlice<UInt8>) -> Int? {
        bytes.contains { $0 > 0x7F } ? nil : bytes.reduce(0) { $0 << 7 | Int($1) }
    }

    private static func synchsafe(_ size: Int) -> [UInt8] { [21, 14, 7, 0].map { UInt8(size >> $0 & 0x7F) } }

    /// Takes out the zero written after each FF so old players didn't mistake the tag for sound.
    private static func resynchronized(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        for (index, byte) in bytes.enumerated() where !(byte == 0 && index > 0 && bytes[index - 1] == 0xFF) { out.append(byte) }
        return out
    }
}
