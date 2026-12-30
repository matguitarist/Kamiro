import AVFoundation
import Foundation

/// A song's title, artist, album and cover (S-071).
public struct SongInfo: Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    /// The picture's file, as it is in the song.
    public var cover: Data?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil, cover: Data? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.cover = cover
    }

    @concurrent
    public static func read(_ url: URL) async -> SongInfo? {
        switch url.pathExtension.lowercased() {
        case "mp3": return try? ID3Tag(file: Data(contentsOf: url, options: .mappedIfSafe)).info
        case "flac": return try? FLACTags(file: Data(contentsOf: url, options: .mappedIfSafe)).info
        default:
            guard let items = try? await AVURLAsset(url: url).load(.commonMetadata) else { return nil }
            var info = SongInfo()
            for item in items {
                switch item.commonKey {
                case .commonKeyTitle: info.title = try? await item.load(.stringValue)
                case .commonKeyArtist: info.artist = try? await item.load(.stringValue)
                case .commonKeyAlbumName: info.album = try? await item.load(.stringValue)
                case .commonKeyArtwork: if info.cover == nil { info.cover = try? await item.load(.dataValue) }
                default: break
                }
            }
            return info
        }
    }
}

/// What to change in songs: nil leaves a value alone, "" takes it out (S-073).
public struct SongEdit: Equatable, Sendable {
    public enum Cover: Equatable, Sendable {
        case remove
        /// A JPEG or PNG file.
        case set(Data)
    }

    public var title: String?
    public var artist: String?
    public var album: String?
    public var cover: Cover?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil, cover: Cover? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.cover = cover
    }

    public var isEmpty: Bool { self == SongEdit() }

    /// What `info` becomes.
    func applied(to info: SongInfo) -> SongInfo {
        func value(_ new: String?, _ old: String?) -> String? { new.map { $0.isEmpty ? nil : $0 } ?? old }
        let picture: Data? = switch cover {
        case nil: info.cover
        case .remove: nil
        case .set(let data): data
        }
        return SongInfo(title: value(title, info.title), artist: value(artist, info.artist), album: value(album, info.album), cover: picture)
    }

    @concurrent
    public func save(to source: URL, trash: TrashCan) async throws -> FileChange {
        guard let before = await SongInfo.read(source) else { throw InfoError.unreadable }
        return try await FileInfo.replace(source, trash: trash) { out in
            switch source.pathExtension.lowercased() {
            case "mp3":
                var tag = try ID3Tag(file: Data(contentsOf: source, options: .mappedIfSafe))
                tag.apply(self)
                try tag.write(to: out, edit: self)
            case "flac":
                var tags = try FLACTags(file: Data(contentsOf: source, options: .mappedIfSafe))
                tags.apply(self)
                try tags.write(to: out)
            default: try await writeM4A(source, to: out)
            }
            guard await SongInfo.read(out) == applied(to: before) else { throw InfoError.notSaved }
        }
    }

    /// Copies the sound as it is, with every other tag. A file with chapters or a video would lose them, so it's refused.
    private func writeM4A(_ source: URL, to out: URL) async throws {
        let asset = AVURLAsset(url: source)
        let (tracks, items, isProtected) = try await asset.load(.tracks, .metadata, .hasProtectedContent)
        guard !isProtected, tracks.count == 1, tracks[0].mediaType == .audio,
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw InfoError.unsupported }
        var kept = items
        func set(_ identifier: AVMetadataIdentifier, _ value: (any NSCopying & NSObjectProtocol)?, _ type: CFString) {
            kept.removeAll { $0.identifier == identifier }
            guard let value else { return }
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.dataType = type as String
            kept.append(item)
        }
        for (identifier, text) in [(AVMetadataIdentifier.iTunesMetadataSongName, title), (.iTunesMetadataArtist, artist), (.iTunesMetadataAlbum, album)] {
            if let text { set(identifier, text.isEmpty ? nil : text as NSString, kCMMetadataBaseDataType_UTF8) }
        }
        switch cover {
        case nil: break
        case .remove: set(.iTunesMetadataCoverArt, nil, kCMMetadataBaseDataType_JPEG)
        case .set(let data):
            set(.iTunesMetadataCoverArt, data as NSData, data.isPNG ? kCMMetadataBaseDataType_PNG : kCMMetadataBaseDataType_JPEG)
        }
        session.metadata = kept
        try await session.export(to: out, as: .m4a)
    }
}

extension Data {
    var isPNG: Bool { starts(with: [0x89, 0x50, 0x4E, 0x47]) }

    /// The new start of a song's file, then its sound straight from the old one.
    static func write(_ parts: [Data], to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        for part in parts { try file.write(contentsOf: part) }
    }
}
