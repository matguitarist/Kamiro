import Foundation

/// Who can do what with an item, as Properties shows it (S-026).
public struct Permissions: Equatable, Sendable {
    public enum Access: Equatable, Sendable {
        case readWrite, readOnly, writeOnly, none

        init(bits: Int) {
            switch (bits & 4 != 0, bits & 2 != 0) {
            case (true, true): self = .readWrite
            case (true, false): self = .readOnly
            case (false, true): self = .writeOnly
            case (false, false): self = .none
            }
        }
    }

    public let owner: String
    public let group: String
    public let ownerAccess: Access
    public let groupAccess: Access
    public let everyoneAccess: Access

    public init(mode: Int, owner: String, group: String) {
        self.owner = owner
        self.group = group
        ownerAccess = Access(bits: mode >> 6 & 7)
        groupAccess = Access(bits: mode >> 3 & 7)
        everyoneAccess = Access(bits: mode & 7)
    }

    public static func of(_ url: URL) -> Permissions? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue else { return nil }
        return Permissions(mode: mode, owner: attributes[.ownerAccountName] as? String ?? "?",
                           group: attributes[.groupOwnerAccountName] as? String ?? "?")
    }
}

/// The Options switches in Properties.
public enum ItemFlags {
    public static func isLocked(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isUserImmutableKey]))?.isUserImmutable == true
    }

    public static func isHidden(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
    }

    public static func setLocked(_ locked: Bool, _ url: URL) throws {
        var values = URLResourceValues()
        values.isUserImmutable = locked
        var target = url
        try target.setResourceValues(values)
    }

    public static func setHidden(_ hidden: Bool, _ url: URL) throws {
        var values = URLResourceValues()
        values.isHidden = hidden
        var target = url
        try target.setResourceValues(values)
    }
}

/// macOS Full Disk Access: one system permission that lets Kamiro browse Desktop, Documents,
/// Downloads, and external or network drives without per-folder prompts.
public enum FullDiskAccess {
    /// Deep link straight to System Settings › Privacy & Security › Full Disk Access.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// Folders macOS protects with per-folder TCC prompts when Full Disk Access is off.
    private static let protectedHomeFolders: Set<String> = ["Desktop", "Documents", "Downloads"]

    /// Checks whether this process has Full Disk Access without triggering any TCC prompt.
    /// Opening TCC.db read-only returns EPERM/EACCES silently when denied and succeeds when granted.
    public static func isGranted(home: URL = .homeDirectory) -> Bool {
        let probes = [
            home.canonical.appending(path: "Library/Application Support/com.apple.TCC/TCC.db").path,
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        return isGranted(probePaths: probes)
    }

    static func isGranted(probePaths: [String]) -> Bool {
        for path in probePaths {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return true
            }
            if errno == EPERM || errno == EACCES {
                return false
            }
        }
        return false
    }

    /// True when `url` is a TCC-protected folder (Desktop, Documents, Downloads, or a mounted
    /// external/network volume) whose background traversal would trigger a per-folder prompt
    /// while Full Disk Access is off.
    public static func isProtectedFolder(_ url: URL, home: URL = .homeDirectory) -> Bool {
        guard url.isFileURL else { return false }
        let path = url.canonical.path
        let homePath = home.canonical.path
        for name in protectedHomeFolders {
            let target = homePath == "/" ? "/\(name)" : "\(homePath)/\(name)"
            if path == target || path.hasPrefix(target + "/") { return true }
        }
        if path == "/Volumes" || path.hasPrefix("/Volumes/") { return true }
        return false
    }
}
