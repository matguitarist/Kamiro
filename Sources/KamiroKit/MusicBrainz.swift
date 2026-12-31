import Foundation
import ImageIO

/// Songs from MusicBrainz, covers from the Cover Art Archive (S-074). Both are free and need no account.
public struct MusicBrainz: SongSource {
    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    /// What the servers are told is asking: MusicBrainz wants the app, its version and where to reach its maker.
    static let client = client(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)

    static func client(version: String?) -> String {
        "Kamiro/\(version ?? "0") ( https://github.com/matguitarist/Kamiro )"
    }
    /// MusicBrainz allows one request a second, and turns some away when it's busy for everyone.
    static let attempts = 10
    static let shownMatches = 12

    private let fetch: Fetch
    private let pace: Pace

    /// `pause` is the time between two requests; tests need none.
    public init(pause: Duration = .milliseconds(1500), fetch: @escaping Fetch = MusicBrainz.online) {
        self.fetch = fetch
        pace = Pace(pause: pause)
    }

    /// No cookies and nothing kept on disk.
    private static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpAdditionalHeaders = ["User-Agent": client, "Accept-Language": "en"]
        settings.timeoutIntervalForRequest = 20
        settings.httpShouldSetCookies = false
        return URLSession(configuration: settings)
    }()

    public static let online: Fetch = { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw SongLookupError.unreadable }
        return (data, response)
    }

    // MARK: Songs

    @concurrent
    public func matches(for query: SongQuery) async throws -> [SongMatch] {
        // Official releases of the same length first: a known song has hundreds of live recordings.
        for search in [Self.exact(query), Self.loose(query)] {
            var url = URLComponents(string: "https://musicbrainz.org/ws/2/recording")!
            url.queryItems = [URLQueryItem(name: "query", value: search), URLQueryItem(name: "fmt", value: "json"), URLQueryItem(name: "limit", value: "100")]
            // URLComponents leaves "+" alone, and a server reads it as a space.
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            let (data, status) = try await get(url.url!)
            guard status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw SongLookupError.unreadable }
            let found = Self.ranked(answer.recordings, for: query)
            if !found.isEmpty { return found }
        }
        return []
    }

    static func exact(_ query: SongQuery) -> String {
        func phrase(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var parts = ["+recording:\(phrase(query.title))"]
        if let artist = query.artist { parts.append("+artist:\(phrase(artist))") }
        parts.append("+status:official")
        if let duration = query.duration, duration > 0 {
            let length = Int(duration * 1000)
            parts.append("+dur:[\(max(0, length - 8000)) TO \(length + 8000)]")
        }
        return parts.joined(separator: " ")
    }

    /// The words in any order, of any length and release.
    static func loose(_ query: SongQuery) -> String {
        // Letters and digits only, in lowercase: the rest, and AND, OR and NOT, mean something in a search.
        func words(_ text: String) -> String {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        var parts = ["+recording:(\(words(query.title)))"]
        if let artist = query.artist.map(words), !artist.isEmpty { parts.append("+artist:(\(artist))") }
        return parts.joined(separator: " ")
    }

    struct Answer: Decodable {
        var recordings: [Recording]
    }

    struct Recording: Decodable {
        struct Credit: Decodable {
            var name: String
            var joinphrase: String?
        }

        struct Release: Decodable {
            struct Group: Decodable {
                var id: String
                var kind: String?
                var kinds: [String]?

                enum CodingKeys: String, CodingKey { case id, kind = "primary-type", kinds = "secondary-types" }
            }

            var title: String
            var status: String?
            var date: String?
            var group: Group?

            enum CodingKeys: String, CodingKey { case title, status, date, group = "release-group" }
        }

        var id: String
        var score: Int?
        var title: String
        var length: Int?
        var credits: [Credit]?
        var releases: [Release]?

        enum CodingKeys: String, CodingKey { case id, score, title, length, credits = "artist-credit", releases }
    }

    /// One line per song and album. The song's own album comes first, then studio albums before singles,
    /// compilations and concerts, the closest length, and the recording found on the most releases.
    static func ranked(_ recordings: [Recording], for query: SongQuery) -> [SongMatch] {
        var found: [(match: SongMatch, rank: Double)] = []
        for recording in recordings {
            let releases = recording.releases ?? []
            let artist = (recording.credits ?? []).map { $0.name + ($0.joinphrase ?? "") }.joined()
            let length = recording.length.map { Double($0) / 1000 }
            var rank = Double(recording.score ?? 0) / 10 + min(8, log2(Double(releases.count + 1)))
            if let length, let duration = query.duration { rank -= min(10, abs(length - duration)) }
            for (id, group) in Dictionary(grouping: releases.filter { $0.group != nil }, by: { $0.group!.id }) {
                let first = group.min { ($0.date.nonEmpty ?? "9999") < ($1.date.nonEmpty ?? "9999") }!
                let kinds = Set(first.group?.kinds ?? [])
                var rank = rank
                if let album = query.album, first.title.compare(album, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { rank += 30 }
                if first.group?.kind == "Album", kinds.isEmpty { rank += 8 }
                if kinds.contains("Compilation") { rank -= 2 }
                if kinds.contains("Live") { rank -= 4 }
                if group.allSatisfy({ $0.status != "Official" }) { rank -= 10 }
                let match = SongMatch(id: recording.id + id, title: recording.title, artist: artist, album: first.title,
                                      year: first.date.nonEmpty.map { String($0.prefix(4)) }, duration: length, coverID: id)
                found.append((match, rank))
            }
        }
        var seen: Set<[String]> = []
        return found.sorted { ($0.rank, $1.match.id) > ($1.rank, $0.match.id) }.map(\.match)
            .filter { seen.insert([$0.title.lowercased(), $0.artist.lowercased(), $0.album.lowercased()]).inserted }
            .prefix(shownMatches).map(\.self)
    }

    // MARK: Covers

    @concurrent
    public func cover(of match: SongMatch, size: CoverSize) async throws -> Data? {
        // The album's cover, whichever of its releases has one.
        guard let url = URL(string: "https://coverartarchive.org/release-group/\(match.coverID)/front-\(size.rawValue)") else { return nil }
        let (data, response) = try await asked(URLRequest(url: url))
        if response.statusCode == 404 { return nil }
        guard response.statusCode == 200 else { throw SongLookupError.busy }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { throw SongLookupError.unreadable }
        return data
    }

    // MARK: Asking

    private func get(_ url: URL) async throws -> (Data, Int) {
        for _ in 0..<Self.attempts {
            try await pace.wait()
            let (data, response) = try await asked(URLRequest(url: url))
            if ![429, 503].contains(response.statusCode) { return (data, response.statusCode) }
        }
        throw SongLookupError.busy
    }

    private func asked(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await fetch(request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw SongLookupError.offline
        }
    }

    /// Keeps requests apart.
    private actor Pace {
        private let pause: Duration
        private var next = ContinuousClock.now

        init(pause: Duration) { self.pause = pause }

        func wait() async throws {
            let turn = max(next, .now)
            next = turn + pause
            try await Task.sleep(until: turn, clock: .continuous)
        }
    }
}

private extension String? {
    var nonEmpty: String? { flatMap { $0.isEmpty ? nil : $0 } }
}
