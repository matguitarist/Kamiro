import AppKit
import KamiroKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Edit photo and song info (S-072, S-073)

/// The Edit Info sheet's values, for one or several photos, or songs.
@Observable
final class InfoSession: Identifiable {
    static let symbol = "square.and.pencil"

    let urls: [URL]
    let kind: InfoKind
    /// False on a disk with no Trash, where the originals can't come back.
    let canUndo: Bool
    /// The files are read.
    private(set) var isReady = false

    private(set) var photos: [PhotoInfo] = []
    /// The first photo's date with one; the others move by as much as it does.
    private(set) var originalDate: Date?
    var date: Date?
    var removesPlace = false

    private(set) var songs: [SongInfo] = []
    var title = ""
    var artist = ""
    var album = ""
    /// Nil leaves the covers alone.
    private(set) var cover: SongEdit.Cover?
    /// A chosen picture that can't be read.
    private(set) var coverFailed = false

    /// Find Info Online… (S-074), and the match that filled the fields.
    let finder = SongFinder()
    private(set) var picked: SongMatch.ID?
    private(set) var isGettingCover = false
    /// Why the picked match brought no cover.
    private(set) var coverNote: String?
    private var coverTask: Task<Void, Never>?
    /// The cover before a match's took its place.
    private var ownCover: SongEdit.Cover?
    private var coverIsFromMatch = false

    init(_ urls: [URL], kind: InfoKind) {
        self.urls = urls
        self.kind = kind
        canUndo = urls.allSatisfy { FileUndo.trash.isAvailable(at: $0) }
    }

    func read() async {
        guard !isReady else { return }
        switch kind {
        case .photo:
            photos = await Self.photos(urls)
            originalDate = photos.lazy.compactMap(\.date).first
            date = originalDate
        case .song:
            for url in urls { songs.append(await SongInfo.read(url) ?? SongInfo()) }
            title = shared(\.title) ?? ""
            artist = shared(\.artist) ?? ""
            album = shared(\.album) ?? ""
        }
        isReady = true
    }

    @concurrent
    nonisolated private static func photos(_ urls: [URL]) async -> [PhotoInfo] { urls.map { PhotoInfo.read($0) ?? PhotoInfo() } }

    // MARK: Photos

    var placed: Int { photos.count { $0.hasPlace } }

    /// A photo with no date starts at its file's creation date, read on the Mac's clock.
    func addDate() {
        let created = (try? urls.first?.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now
        date = created.addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT(for: created)))
    }

    var photoEdit: PhotoEdit {
        var edit = PhotoEdit(removesPlace: removesPlace)
        if let date, date != originalDate {
            edit.dates = .init(shift: originalDate.map { date.timeIntervalSince($0) } ?? 0, missing: date)
        }
        return edit
    }

    // MARK: Songs

    /// The value every song has; nil when they differ or none has one.
    private func shared<Value: Equatable>(_ key: KeyPath<SongInfo, Value?>) -> Value? {
        guard let first = songs.first?[keyPath: key], songs.allSatisfy({ $0[keyPath: key] == first }) else { return nil }
        return first
    }

    func differs<Value: Equatable>(_ key: KeyPath<SongInfo, Value?>) -> Bool {
        songs.contains { $0[keyPath: key] != songs.first?[keyPath: key] }
    }

    var shownCover: Data? {
        switch cover {
        case nil: shared(\.cover)
        case .remove: nil
        case .set(let data): data
        }
    }

    var canRemoveCover: Bool { if case .remove = cover { false } else { cover != nil || songs.contains { $0.cover != nil } } }

    func removeCover() {
        stopCover()
        coverIsFromMatch = false
        cover = songs.contains { $0.cover != nil } ? .remove : nil
        coverFailed = false
    }

    func chooseCover(_ url: URL) async {
        if let data = await Self.picture(url) {
            stopCover()
            coverIsFromMatch = false
            cover = .set(data)
            coverFailed = false
        } else {
            coverFailed = true
        }
    }

    @concurrent
    nonisolated private static func picture(_ url: URL) async -> Data? { CoverPicture.read(url) }

    // MARK: Found online

    /// Looks up what the fields say now, or the file's name.
    func findOnline() {
        guard kind == .song, urls.count == 1, let url = urls.first else { return }
        picked = nil
        coverNote = nil
        finder.find { [self] in
            let length = await ItemFacts.media(of: url).duration
            return SongQuery(title: title, artist: artist, album: album, fileName: url.lastPathComponent, duration: length)
        }
    }

    /// Fills the fields with a match, then its cover. A match with no cover leaves the song's own.
    func pick(_ id: SongMatch.ID?) {
        guard id != picked, let match = finder.matches.first(where: { $0.id == id }) else { return }
        picked = id
        title = match.title
        artist = match.artist
        album = match.album
        stopCover()
        if coverIsFromMatch {
            cover = ownCover
            coverIsFromMatch = false
        }
        coverFailed = false
        isGettingCover = true
        coverTask = Task {
            do {
                let data = try await SongFinder.source.cover(of: match, size: .full)
                let picture = await Self.picture(data)
                guard !Task.isCancelled else { return }
                if let picture {
                    ownCover = cover
                    cover = .set(picture)
                    coverIsFromMatch = true
                } else {
                    coverNote = String(localized: "No cover online for this album. The song keeps its own.")
                }
            } catch {
                guard !Task.isCancelled else { return }
                coverNote = String(localized: "The cover couldn’t be downloaded. The song keeps its own.")
            }
            isGettingCover = false
        }
    }

    private func stopCover() {
        coverTask?.cancel()
        coverTask = nil
        isGettingCover = false
        coverNote = nil
    }

    /// The sheet closed.
    func stopFinding() {
        finder.stop()
        stopCover()
    }

    func settleFinding() async {
        await finder.settle()
        await coverTask?.value
    }

    @concurrent
    nonisolated private static func picture(_ data: Data?) async -> Data? { data.flatMap { CoverPicture.read($0) } }

    var songEdit: SongEdit {
        func change(_ text: String, _ key: KeyPath<SongInfo, String?>) -> String? {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Differing values left empty stay as they are.
            return text == shared(key) ?? "" ? nil : text
        }
        return SongEdit(title: urls.count == 1 ? change(title, \.title) : nil, artist: change(artist, \.artist),
                        album: change(album, \.album), cover: cover)
    }

    var canSave: Bool { isReady && !isGettingCover && !(kind == .photo ? photoEdit.isEmpty : songEdit.isEmpty) }
}

/// Counts saved edits, so open Properties windows read their file again.
@Observable
final class InfoEdits {
    static let shared = InfoEdits()
    fileprivate(set) var count = 0
}

extension BrowserModel {
    /// The selected photos or songs, in the list's order; empty when something else is selected too.
    private var infoTargets: [URL] {
        let chosen = selectedItems
        guard chosen.allSatisfy({ $0.url.isFileURL && !$0.isFolder && $0.symlinkTarget == nil }) else { return [] }
        return orderedSelection.filter { !FileUndo.inUse.contains($0) }
    }

    /// "Edit Photo Info…" or "Edit Info of 3 Songs…"; nil when the selection can't be edited.
    var infoTitle: String? {
        let targets = infoTargets
        return InfoKind.shared(by: targets).map { $0.title(targets.count) + "…" }
    }

    func beginEditingInfo() {
        let targets = infoTargets
        guard let kind = InfoKind.shared(by: targets) else { return }
        editingInfo = InfoSession(targets, kind: kind)
    }

    /// The sheet's Save: one Undo brings every original back.
    func saveInfo(_ session: InfoSession) {
        guard session.canSave else { return }
        editingInfo = nil
        let urls = session.urls, trash = FileUndo.trash, kind = session.kind
        let photoEdit = session.photoEdit, songEdit = session.songEdit
        FileUndo.perform(kind.title(1), on: urls) {
            var outcome = FileUndo.Outcome()
            var changes: [FileChange] = []
            var failed = 0
            for url in urls {
                do {
                    changes.append(try await kind == .photo ? photoEdit.save(to: url, trash: trash) : songEdit.save(to: url, trash: trash))
                } catch {
                    outcome.failed("Couldn't change the info of \(url.path)", error)
                    failed += 1
                    let first = outcome.notRenamed?.message ?? InfoError.message(error, url.lastPathComponent)
                    outcome.notRenamed = RenameFailure(count: failed, message: first)
                }
            }
            outcome.change = .batch(changes)
            return outcome
        } then: { [weak self] outcome in
            InfoEdits.shared.count += 1
            self?.infoFailure = outcome.notRenamed
            self?.show(urls)
        }
    }
}

extension InfoKind {
    func title(_ count: Int) -> String {
        switch self {
        case .photo: count == 1 ? String(localized: "Edit Photo Info") : String(localized: "Edit Info of \(count) Photos")
        case .song: count == 1 ? String(localized: "Edit Song Info") : String(localized: "Edit Info of \(count) Songs")
        }
    }
}

extension InfoError {
    nonisolated static func message(_ error: any Error, _ name: String) -> String {
        switch error as? InfoError {
        case .locked: String(localized: "“\(name)” is locked. Unlock it in Properties first.")
        case .unreadable: String(localized: "“\(name)” couldn’t be read.")
        case .unsupported: String(localized: "“\(name)” has parts Kamiro can’t keep, such as chapters or copy protection, so it wasn’t changed.")
        case .notSaved: String(localized: "“\(name)” didn’t take the changes, so it was left as it was.")
        case nil: error.localizedDescription
        }
    }
}

extension PhotoInfo {
    /// "45.5017° N, 73.5673° W"
    var placeText: String? {
        guard let latitude, let longitude else { return nil }
        func degrees(_ value: Double) -> String { abs(value).formatted(.number.precision(.fractionLength(0...4))) }
        let north = latitude < 0 ? String(localized: "S", comment: "South, after a latitude") : String(localized: "N", comment: "North, after a latitude")
        let east = longitude < 0 ? String(localized: "W", comment: "West, after a longitude") : String(localized: "E", comment: "East, after a longitude")
        return "\(degrees(latitude))° \(north), \(degrees(longitude))° \(east)"
    }
}

/// The values on top, what happens to the originals below.
struct EditInfoSheet: View {
    @Bindable var session: InfoSession
    let save: () -> Void
    @State private var choosingCover = false
    @AppStorage(Prefs.findSongInfo, store: Prefs.defaults) private var findsOnline = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(verbatim: session.kind.title(session.urls.count))
                    .font(.headline)
                if session.urls.count == 1, let name = session.urls.first?.lastPathComponent {
                    Text(verbatim: name)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Group {
                if session.kind == .photo {
                    photo
                } else {
                    song
                    if findsOnline, session.urls.count == 1 { SongMatches(session: session) }
                }
            }
            .disabled(!session.isReady)
            HStack(spacing: Space.lg) {
                status
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                HStack(spacing: Space.sm) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Save", action: save)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!session.canSave)
                }
            }
        }
        .padding(Space.xl)
        .frame(width: 480)
        .noInitialFocus()
        .task { await session.read() }
        .onDisappear { session.stopFinding() }
    }

    @ViewBuilder private var status: some View {
        if session.isGettingCover {
            Text("Getting the cover…")
        } else if !session.canSave {
            Text("No changes yet.")
        } else if !session.canUndo {
            Text("This disk has no Trash. You can’t undo this action.")
        } else {
            Text(session.urls.count == 1 ? "The original goes to the Trash." : "The originals go to the Trash.")
        }
    }

    // MARK: Photos

    private var photo: some View {
        Form {
            LabeledContent("Date Taken:") {
                VStack(alignment: .leading, spacing: Space.xs) {
                    if let date = Binding($session.date) {
                        DatePicker("Date Taken", selection: date, displayedComponents: [.date, .hourAndMinute])
                            .labelsHidden()
                            // The camera's own clock, whatever the Mac's time zone.
                            .environment(\.timeZone, PhotoInfo.clock)
                    } else {
                        HStack(spacing: Space.sm) {
                            Text("None")
                                .foregroundStyle(.secondary)
                            Button("Add Date") { session.addDate() }
                        }
                    }
                    if session.urls.count > 1, session.originalDate != nil {
                        Text("The other photos move by as much, so the time between them stays. Photos with no date get this one.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.bottom, Space.sm)
                    }
                }
            }
            LabeledContent("Location:") {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(verbatim: place)
                        .foregroundStyle(session.placed == 0 ? .secondary : .primary)
                    if session.placed > 0 { Toggle("Remove location", isOn: $session.removesPlace) }
                }
            }
        }
        .formStyle(.columns)
    }

    private var place: String {
        if session.placed == 0 { return String(localized: "None") }
        if session.urls.count == 1 { return session.photos.first?.placeText ?? "" }
        return String(localized: "\(session.placed) of \(session.urls.count) photos")
    }

    // MARK: Songs

    private var song: some View {
        HStack(alignment: .top, spacing: Space.lg) {
            VStack(alignment: .leading, spacing: Space.sm) {
                cover
                Button("Choose Cover…") { choosingCover = true }
                Button("Remove Cover") { session.removeCover() }
                    .disabled(!session.canRemoveCover)
            }
            .controlSize(.small)
            Form {
                if session.urls.count == 1 {
                    LabeledContent("Title:") { field("Title", $session.title, differs: false) }
                }
                LabeledContent("Artist:") { field("Artist", $session.artist, differs: session.differs(\.artist)) }
                LabeledContent("Album:") { field("Album", $session.album, differs: session.differs(\.album)) }
                if session.coverFailed {
                    Label("That picture couldn’t be read.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.columns)
            .textFieldStyle(.roundedBorder)
        }
        .fileImporter(isPresented: $choosingCover, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            Task { await session.chooseCover(url) }
        }
    }

    private func field(_ name: LocalizedStringKey, _ text: Binding<String>, differs: Bool) -> some View {
        TextField(name, text: text, prompt: Text(differs ? "Several values" : "None"))
            .labelsHidden()
    }

    private var cover: some View {
        ZStack {
            RoundedRectangle(cornerRadius: Radius.control)
                .fill(.quaternary)
            if let image = session.shownCover.flatMap(NSImage.init(data:)) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
            if session.isGettingCover { ProgressView() }
        }
        .frame(width: 120, height: 120)
        .clipShape(.rect(cornerRadius: Radius.control))
        .accessibilityElement()
        .accessibilityLabel("Cover")
        .accessibilityValue(session.shownCover == nil ? Text("None") : Text(verbatim: ""))
    }
}
