import AppKit
import KamiroKit
import SwiftUI

/// Find Info Online… in Edit Song Info (S-074). Off until Settings › Tools turns it on; asks only on a click.
@Observable
final class SongFinder {
    enum State: Equatable {
        case idle, searching, done
        case failed(SongLookupError)
    }

    /// One for the whole app, so requests keep their pace. Test runs never go online.
    static let source: any SongSource = Store.isOverridden ? SampleSongs(folder: Store.seedFolder) : MusicBrainz()
    static var isOn: Bool { Prefs.defaults.bool(forKey: Prefs.findSongInfo) }

    private(set) var state = State.idle
    private(set) var matches: [SongMatch] = []
    /// The title last looked up, for "No match".
    private(set) var title = ""
    /// Small covers by coverID.
    private(set) var thumbnails: [String: Data] = [:]
    private var task: Task<Void, Never>?

    func find(_ query: @escaping () async -> SongQuery?) {
        stop()
        state = .searching
        matches = []
        task = Task {
            do {
                guard let query = await query() else {
                    if !Task.isCancelled { state = .done }
                    return
                }
                title = query.title
                let found = try await Self.source.matches(for: query)
                guard !Task.isCancelled else { return }
                matches = found
                state = .done
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error as? SongLookupError ?? .unreadable)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        if state == .searching { state = .idle }
    }

    func settle() async { await task?.value }

    func loadThumbnail(of match: SongMatch) async {
        guard thumbnails[match.coverID] == nil, let data = try? await Self.source.cover(of: match, size: .small) else { return }
        thumbnails[match.coverID] = data
    }
}

extension SongLookupError {
    var message: String {
        switch self {
        case .busy: String(localized: "MusicBrainz is busy. Try again in a minute.")
        case .offline: String(localized: "MusicBrainz can’t be reached. Check your internet connection.")
        case .unreadable: String(localized: "MusicBrainz sent an answer Kamiro can’t read. Try again later.")
        }
    }
}

/// The button, and the matches under it. Picking one fills the sheet; only Save changes the file.
struct SongMatches: View {
    let session: InfoSession
    private var finder: SongFinder { session.finder }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Button("Find Info Online…") { session.findOnline() }
                    .disabled(finder.state == .searching)
                    .help(String(localized: "Look this song up on MusicBrainz"))
                if finder.state == .searching {
                    ProgressView()
                        .controlSize(.small)
                    Text("Searching MusicBrainz…")
                        .foregroundStyle(.secondary)
                    Button("Stop") { finder.stop() }
                }
            }
            message
                .fixedSize(horizontal: false, vertical: true)
            if !finder.matches.isEmpty {
                List(finder.matches, selection: Binding { session.picked } set: { session.pick($0) }) { match in
                    SongMatchRow(match: match, thumbnail: finder.thumbnails[match.coverID])
                        .task { await finder.loadThumbnail(of: match) }
                }
                .listStyle(.bordered)
                .frame(height: 200)
                .accessibilityLabel("Matches")
            }
        }
    }

    @ViewBuilder private var message: some View {
        switch finder.state {
        case .idle, .searching: EmptyView()
        case .done where finder.matches.isEmpty:
            Text("No match for “\(finder.title)”. Check the title and artist.")
                .foregroundStyle(.secondary)
                .lineLimit(3)
        case .done:
            Text(session.coverNote ?? String(localized: "Pick the right one to fill in the info."))
                .foregroundStyle(.secondary)
        case .failed(let error):
            Label(error.message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        }
    }
}

private struct SongMatchRow: View {
    let match: SongMatch
    let thumbnail: Data?

    var body: some View {
        HStack(spacing: Space.sm) {
            ZStack {
                Rectangle()
                    .fill(.quaternary)
                if let image = thumbnail.flatMap(NSImage.init(data:)) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "music.note")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 36, height: 36)
            .clipShape(.rect(cornerRadius: Space.xs))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: match.year.map { "\(match.album) (\($0))" } ?? match.album)
                    .lineLimit(1)
                Text(verbatim: "\(match.title) – \(match.artist)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .help(Text(verbatim: "\(match.album)\n\(match.title) – \(match.artist)"))
            Spacer(minLength: Space.sm)
            if let length = MediaFacts(duration: match.duration).durationText {
                Text(verbatim: length)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The switch in Settings › Tools.
struct FindSongInfoSettings: View {
    @AppStorage(Prefs.findSongInfo, store: Prefs.defaults) private var isOn = false

    var body: some View {
        Section {
            Toggle(isOn: $isOn) {
                Text("Find song info online")
                Text("Adds Find Info Online… when you edit a song’s info.")
            }
        } header: {
            Text("Online")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Kamiro asks MusicBrainz only when you click the button. It sends the song’s title, artist and length, or the file’s name when it has no title. Covers come from the Cover Art Archive.")
                    .foregroundStyle(.secondary)
                Link("About MusicBrainz", destination: URL(string: "https://musicbrainz.org/doc/About")!)
            }
            .font(.callout)
        }
    }
}

/// What test runs find: two albums of one song, the second with no cover.
nonisolated struct SampleSongs: SongSource {
    let folder: URL

    func matches(for query: SongQuery) async throws -> [SongMatch] {
        if query.title == "Offline" { throw SongLookupError.offline }
        guard query.artist == "The Owls" else { return [] }
        return [SongMatch(id: "1", title: "Night Drive", artist: "The Owls", album: "Nocturnes", year: "2024", duration: query.duration, coverID: "Lotus.png"),
                SongMatch(id: "2", title: "Night Drive (Live)", artist: "The Owls", album: "Live in Montréal", year: "2025", duration: 254, coverID: "none")]
    }

    func cover(of match: SongMatch, size: CoverSize) async throws -> Data? {
        try? Data(contentsOf: folder.appending(path: match.coverID))
    }
}
