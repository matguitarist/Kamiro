import Foundation

/// Files whose info Kamiro can change without touching the picture or the sound (S-072, S-073).
public enum InfoKind: Sendable, Equatable {
    case photo, song

    public init?(_ url: URL) {
        switch url.pathExtension.lowercased() {
        // Not PNG: ImageIO reports success and leaves its old date and place in the file.
        case "jpg", "jpeg", "heic", "heif", "tif", "tiff": self = .photo
        case "mp3", "m4a", "flac": self = .song
        default: return nil
        }
    }

    /// The kind all of `urls` share.
    public static func shared(by urls: [URL]) -> InfoKind? {
        guard let first = urls.first.flatMap(InfoKind.init), urls.allSatisfy({ InfoKind($0) == first }) else { return nil }
        return first
    }
}

/// Why a file's info couldn't be changed. The app has the words.
public enum InfoError: Error, Equatable {
    case locked
    case unreadable
    /// The file holds something Kamiro can't write back whole (chapters, copy protection, a damaged tag).
    case unsupported
    /// The new file didn't read back as asked, so the original was kept.
    case notSaved
}

public enum FileInfo {
    /// Makes the edited file in a staging folder, checks it, and puts it in the original's place with its
    /// dates, Finder tags and permissions. The original goes to the Trash, so one Undo brings it back;
    /// on a disk without one it's deleted and nothing can be undone (an empty change).
    static func replace(_ source: URL, trash: TrashCan, make: (_ out: URL) async throws -> Void) async throws -> FileChange {
        if ItemFlags.isLocked(source) { throw InfoError.locked }
        let staging = try Archive.stagingFolder(near: source.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: staging) }
        let out = staging.appending(path: source.lastPathComponent)
        try await make(out)
        try copyAttributes(from: source, to: out)
        let aside = try trash.setAside(source)
        do {
            try FileManager.default.moveItem(at: out, to: source)
        } catch {
            try? aside.putBack()
            throw error
        }
        try? aside.finish()
        return aside.isTrashed ? .batch([.trashed([aside.move]), .made([source])]) : .batch([])
    }

    /// Finder tags, permissions and the creation date; the modification date is now.
    private static func copyAttributes(from source: URL, to out: URL) throws {
        guard copyfile(source.path, out.path, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        var dates: [FileAttributeKey: Any] = [.modificationDate: Date.now]
        dates[.creationDate] = try FileManager.default.attributesOfItem(atPath: source.path)[.creationDate]
        try FileManager.default.setAttributes(dates, ofItemAtPath: out.path)
    }
}
