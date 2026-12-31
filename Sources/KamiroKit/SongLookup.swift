import Foundation

/// What to look a song up with (S-074).
public struct SongQuery: Equatable, Sendable {
    public var title: String
    public var artist: String?
    /// Only orders the matches: it isn't sent.
    public var album: String?
    public var duration: TimeInterval?

    public init(title: String, artist: String? = nil, album: String? = nil, duration: TimeInterval? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
    }

    /// The song's own words, or its file's name when it has no title; nil when neither says anything.
    public init?(title: String, artist: String, album: String, fileName: String, duration: TimeInterval?) {
        func text(_ value: String) -> String? {
            let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : value
        }
        let named = Self.parts(ofFileName: fileName)
        guard let words = text(title) ?? named.title else { return nil }
        self.init(title: Self.plainTitle(words),
                  artist: (text(artist) ?? (text(title) == nil ? named.artist : nil)).map(Self.plainArtist),
                  album: text(album), duration: duration)
    }

    /// "Radiohead - 06 - Karma Police.mp3" says the artist and the title; "06. Karma Police.mp3" only the title.
    static func parts(ofFileName name: String) -> (title: String?, artist: String?) {
        let stem = (name as NSString).deletingPathExtension.replacing("_", with: " ")
        // "99 Luftballons" keeps its number: a track number starts with a zero or ends with a dot or a dash.
        let isNumber = /^\s*\d{1,3}\s*$/
        var parts = stem.replacing(/^\s*(?:\d{1,3}\s*[.\-)]\s*|0\d{1,2}\s+)/, with: "").components(separatedBy: " - ")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if parts.count > 1 { parts.removeAll { $0.wholeMatch(of: isNumber) != nil } }
        return (parts.last, parts.count > 1 ? parts.first : nil)
    }

    /// Without "(feat. …)" and "(2011 Remaster)", which MusicBrainz keeps out of titles.
    static func plainTitle(_ title: String) -> String {
        let plain = title.replacing(/(?i)\s*[(\[](?:feat|ft|featuring)\b[^)\]]*[)\]]/, with: "")
            .replacing(/(?i)\s*[(\[][^)\]]*\bremaster(?:ed)?\b[^)\]]*[)\]]/, with: "")
            .replacing(/(?i)\s+-\s+[^-]*\bremaster(?:ed)?\b[^-]*$/, with: "")
            .trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? title : plain
    }

    static func plainArtist(_ artist: String) -> String {
        let plain = artist.replacing(/(?i)\s+(?:feat|ft|featuring)\b.*$/, with: "").trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? artist : plain
    }
}

/// One answer: a recording on an album.
public struct SongMatch: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String
    public var year: String?
    public var duration: TimeInterval?
    /// What the source finds the cover by.
    public var coverID: String

    public init(id: String, title: String, artist: String, album: String, year: String? = nil, duration: TimeInterval? = nil, coverID: String) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.duration = duration
        self.coverID = coverID
    }
}

/// Why a lookup gave nothing. The app has the words.
public enum SongLookupError: Error, Equatable {
    case busy, offline, unreadable
}

public enum CoverSize: Int, Sendable { case small = 250, full = 1200 }

/// Somewhere songs are looked up. MusicBrainz is the first.
public protocol SongSource: Sendable {
    /// The best matches first; empty when there's none.
    func matches(for query: SongQuery) async throws -> [SongMatch]
    /// The front cover's file; nil when there's none.
    func cover(of match: SongMatch, size: CoverSize) async throws -> Data?
}
