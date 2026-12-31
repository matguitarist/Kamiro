import Foundation
import Synchronization
import Testing
@testable import KamiroKit

/// Answers in turn, and remembers what was asked.
private final class Server: Sendable {
    private let state: Mutex<(answers: [(Int, String)], asked: [URL])>

    init(_ answers: [(Int, String)]) { state = Mutex((answers, [])) }

    var asked: [URL] { state.withLock { $0.asked } }

    var source: MusicBrainz {
        MusicBrainz(pause: .zero) { [self] request in
            let (status, body) = state.withLock { state in
                state.asked.append(request.url!)
                return state.answers.count > 1 ? state.answers.removeFirst() : state.answers[0]
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

private let none = #"{"count": 0, "recordings": []}"#
private let karma = SongQuery(title: "Karma Police", artist: "Radiohead", duration: 264)

@Test func theStudioAlbumComesFirst() async throws {
    let server = Server([(200, musicBrainzAnswer)])
    let found = try await server.source.matches(for: karma)
    #expect(found.first?.album == "OK Computer" && found.first?.artist == "Radiohead" && found.first?.year == "1997", "\(found.map(\.album))")
    #expect(found.count <= MusicBrainz.shownMatches && Set(found.map(\.id)).count == found.count)
    #expect(found.count { $0.album == "OK Computer" } == 1)
    // The album the song says it's on wins.
    var other = karma
    other.album = "hit club 97.3"
    #expect(try await server.source.matches(for: other).first?.album == "Hit Club 97.3")
}

@Test func onlyTheTitleArtistAndLengthAreSent() async throws {
    let server = Server([(200, none)])
    let query = SongQuery(title: #"Say "Hi" + Bye"#, artist: "AC/DC", album: "Secret Album", duration: 200)
    #expect(try await server.source.matches(for: query).isEmpty)
    let sent = server.asked.compactMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "query" }?.value }
    #expect(sent == [#"+recording:"Say \"Hi\" + Bye" +artist:"AC/DC" +status:official +dur:[192000 TO 208000]"#, "+recording:(say hi bye) +artist:(ac dc)"])
    #expect(server.asked.allSatisfy { $0.host() == "musicbrainz.org" && !$0.absoluteString.contains("+") && !$0.absoluteString.contains("Secret") })
}

@Test func aBusyServerIsAskedAgainThenGivenUp() async throws {
    let busy = Server([(503, "{}"), (503, "{}"), (200, musicBrainzAnswer)])
    #expect(try await !busy.source.matches(for: karma).isEmpty)
    #expect(busy.asked.count == 3)
    let down = Server([(503, "{}")])
    await #expect(throws: SongLookupError.busy) { try await down.source.matches(for: karma) }
    #expect(down.asked.count == MusicBrainz.attempts)
    await #expect(throws: SongLookupError.unreadable) { try await Server([(200, "<html>")]).source.matches(for: karma) }
    let offline = MusicBrainz(pause: .zero) { _ in throw URLError(.notConnectedToInternet) }
    await #expect(throws: SongLookupError.offline) { try await offline.matches(for: karma) }
}

@Test func onlyAMissingCoverIsNoCover() async throws {
    let match = SongMatch(id: "1", title: "", artist: "", album: "", coverID: "abc")
    let missing = Server([(404, "")])
    #expect(try await missing.source.cover(of: match, size: .small) == nil)
    await #expect(throws: SongLookupError.unreadable) { try await Server([(200, "<html>")]).source.cover(of: match, size: .full) }
    await #expect(throws: SongLookupError.busy) { try await Server([(503, "")]).source.cover(of: match, size: .full) }
    #expect(missing.asked.first?.absoluteString == "https://coverartarchive.org/release-group/abc/front-250")
}

@Test(arguments: [
    ("Radiohead - Karma Police.mp3", "Karma Police", "Radiohead"), ("06 Karma Police.mp3", "Karma Police", nil),
    ("6. Karma Police.flac", "Karma Police", nil), ("Radiohead - 06 - Karma_Police.m4a", "Karma Police", "Radiohead"),
    ("99 Luftballons.mp3", "99 Luftballons", nil), ("1999.mp3", "1999", nil),
    ("01 - Radiohead - Karma Police.mp3", "Karma Police", "Radiohead"),
] as [(String, String, String?)]) func fileNamesSayTheTitleAndArtist(_ name: String, _ title: String, _ artist: String?) {
    let query = SongQuery(title: "", artist: "", album: "", fileName: name, duration: nil)
    #expect(query?.title == title && query?.artist == artist, "\(String(describing: query))")
}

@Test func theSongsOwnWordsWinOverTheFileName() {
    let query = SongQuery(title: "Karma Police (2011 Remaster) [feat. Someone]", artist: "Radiohead feat. Someone", album: "", fileName: "x - y.mp3", duration: nil)
    #expect(query == SongQuery(title: "Karma Police", artist: "Radiohead"))
    #expect(SongQuery(title: "Time", artist: "", album: "", fileName: "Pink Floyd - Time.mp3", duration: nil)?.artist == nil)
    #expect(SongQuery(title: "Song - Remastered 2009", artist: "", album: "", fileName: "", duration: nil)?.title == "Song")
    #expect(SongQuery(title: " ", artist: "", album: "", fileName: "", duration: nil) == nil)
}

@Test func theServersAreToldWhichAppAsks() {
    #expect(MusicBrainz.client(version: "1.7.1") == "Kamiro/1.7.1 ( https://github.com/matguitarist/Kamiro )")
}

/// Asks the real servers: KAMIRO_ONLINE=1 swift test --filter onlineLookup
@Test(.enabled(if: ProcessInfo.processInfo.environment["KAMIRO_ONLINE"] != nil)) func onlineLookup() async throws {
    let source = MusicBrainz()
    let found = try await source.matches(for: karma)
    print("ONLINE", found.map { "\($0.album) \($0.year ?? "-") \($0.duration ?? 0)" })
    #expect(found.first?.album == "OK Computer")
    let cover = try await source.cover(of: try #require(found.first), size: .full)
    print("ONLINE cover", cover?.count ?? 0)
    #expect(cover != nil)
}
