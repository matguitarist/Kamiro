import Foundation

/// Where trashed items go: the real Trash, or a folder in /tmp for tests and the self-test.
public struct TrashCan: Sendable {
    public let folder: URL?
    private let isMissing: Bool

    private init(folder: URL?, isMissing: Bool = false) {
        self.folder = folder
        self.isMissing = isMissing
    }

    public static let system = TrashCan(folder: nil)
    public static func folder(_ url: URL) -> TrashCan { TrashCan(folder: url) }
    /// A disk without a Trash (most servers' shares), for tests.
    public static let missing = TrashCan(folder: nil, isMissing: true)

    /// The item's disk has no Trash: it can only be deleted for good.
    public struct NoTrash: LocalizedError, Equatable {
        public let name: String
        public var errorDescription: String? { "“\(name)” is on a disk that has no Trash." }
    }

    /// Moves `url` to the Trash and returns where it went, so it can be put back.
    /// Throws NoTrash when its disk has none.
    public func put(_ url: URL) throws -> URL {
        if isMissing { throw NoTrash(name: url.lastPathComponent) }
        if let folder {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let target = folder.appending(path: Naming.free(url.lastPathComponent, isFolder: isFolder, in: folder))
            try FileManager.default.moveItem(at: url, to: target)
            return target.canonical
        }
        var result: NSURL?
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        } catch CocoaError.featureUnsupported {
            throw NoTrash(name: url.lastPathComponent)
        }
        return (result as URL?)?.canonical ?? url
    }

    /// False on a server's share with no Trash, where Replace deletes the old item: the conflict
    /// sheet says so. A local disk always counts as having one, made when first needed.
    public func isAvailable(at url: URL) -> Bool {
        if isMissing { return false }
        if folder != nil { return true }
        let parent = url.deletingLastPathComponent()
        guard (try? parent.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal == false else { return true }
        return (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: parent, create: false)) != nil
    }

    /// Takes `url` out of the way for the item replacing it: to the Trash or, on a disk without
    /// one, under a hidden name beside it until the new item is in place.
    func setAside(_ url: URL) throws -> SetAside {
        do {
            return SetAside(move: FileMove(from: url, to: try put(url)), isTrashed: true)
        } catch let error as NoTrash {
            guard !isAvailable(at: url) else { throw error }
            let hidden = url.deletingLastPathComponent().appending(path: ".Kamiro-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: url, to: hidden)
            return SetAside(move: FileMove(from: url, to: hidden), isTrashed: false)
        }
    }
}

/// An item out of the way while another takes its place.
struct SetAside {
    let move: FileMove
    let isTrashed: Bool

    /// The new item didn't make it: the old one goes back.
    func putBack() throws { try FileManager.default.moveItem(at: move.to, to: move.from) }

    /// The new item is in place. An old one that couldn't go to the Trash is deleted.
    func finish() throws {
        if !isTrashed { try FileManager.default.removeItem(at: move.to) }
    }
}

/// One item moved or renamed.
public struct FileMove: Hashable, Sendable {
    public let from: URL
    public let to: URL

    public init(from: URL, to: URL) {
        self.from = from.canonical
        self.to = to.canonical
    }

    public var reversed: FileMove { FileMove(from: to, to: from) }
}

/// What a file action changed on disk, kept for Undo. Everything reduces to moves and
/// trashing: undoing a copy trashes it, undoing a trash moves the item back.
public indirect enum FileChange: Equatable, Sendable {
    /// Moved or renamed.
    case moved([FileMove])
    /// Made by a copy, New Folder or New File.
    case made([URL])
    /// Sent to the Trash: `from` is where it was, `to` where it is now.
    case trashed([FileMove])
    /// Several changes in the order they happened.
    case batch([FileChange])

    public var isEmpty: Bool {
        switch self {
        case .moved(let list), .trashed(let list): list.isEmpty
        case .made(let list): list.isEmpty
        case .batch(let list): list.allSatisfy(\.isEmpty)
        }
    }

    /// Reverses this change on disk and returns what was done, whose own undo is the Redo.
    /// An item that can't go back (its old place is taken, it left the Trash) goes to `failed`
    /// and stays where it is; the others still go back.
    public func undo(trash: TrashCan, failed: (any Error) -> Void) -> FileChange {
        switch self {
        case .moved(let moves), .trashed(let moves):
            var done: [FileMove] = []
            for move in moves.reversed() {
                do {
                    try FileManager.default.moveItem(at: move.to, to: move.from)
                    done.append(move.reversed)
                } catch { failed(error) }
            }
            return .moved(done)
        case .made(let urls):
            var done: [FileMove] = []
            for url in urls.reversed() {
                do { done.append(FileMove(from: url, to: try trash.put(url))) } catch { failed(error) }
            }
            return .trashed(done)
        case .batch(let changes):
            return .batch(changes.reversed().filter { !$0.isEmpty }.map { $0.undo(trash: trash, failed: failed) })
        }
    }
}
