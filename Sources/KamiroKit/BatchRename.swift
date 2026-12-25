import Foundation

/// How several items are renamed at once (S-064). The rules add up, in this order: a new name or
/// find and replace, the case, the text before and after, the date, the number. Text typed in a
/// field keeps its own case, and extensions never change.
public struct RenameRules: Equatable, Sendable {
    public enum Letters: String, CaseIterable, Sendable { case same, lower, upper, title, kebab, snake }
    public enum Stamp: String, CaseIterable, Sendable { case none, created, modified }
    public enum Place: String, CaseIterable, Sendable { case none, before, after }

    /// Replaces the whole name; empty keeps the current ones.
    public var name = ""
    public var find = ""
    public var replacement = ""
    public var before = ""
    public var after = ""
    public var letters = Letters.same
    /// "2026-12-24", before the name so that names sort by date.
    public var stamp = Stamp.none
    public var number = Place.none
    public var start = 1
    /// 3 makes "001".
    public var digits = 1

    public init() {}

    /// The new name of the item at `index` in the list, or its current one when nothing changes it.
    /// Empty when the rules leave nothing of the name.
    public func name(for item: FileItem, at index: Int, calendar: Calendar = .current) -> String {
        let old = item.url.lastPathComponent
        let (stem, ext) = Self.split(old, isFolder: item.isFolder)
        var new = name.isEmpty ? stem : name
        if name.isEmpty, !find.isEmpty {
            new = new.replacingOccurrences(of: find, with: replacement, options: .caseInsensitive)
        }
        var parts = [before + cased(new) + after]
        if let date = stamp == .created ? item.created : stamp == .modified ? item.modified : nil {
            parts.insert(Self.text(date, calendar), at: 0)
        }
        if number != .none {
            let digits = String(max(0, min(start, 999_999_999)) + index)
            let text = String(repeating: "0", count: max(0, self.digits - digits.count)) + digits
            parts.insert(text, at: number == .before ? 0 : parts.count)
        }
        new = parts.filter { !$0.isEmpty }.joined(separator: letters == .kebab ? "-" : letters == .snake ? "_" : " ")
        if new == stem { return old }
        // "report copy" without "copy" leaves a space before the extension.
        new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        return new.isEmpty || ext.isEmpty ? new : "\(new).\(ext)"
    }

    private func cased(_ text: String) -> String {
        switch letters {
        case .same: text
        case .lower: text.lowercased()
        case .upper: text.uppercased()
        case .title: text.capitalized
        case .kebab: words(text, "-")
        case .snake: words(text, "_")
        }
    }

    private func words(_ text: String, _ separator: String) -> String {
        text.split { !$0.isLetter && !$0.isNumber }.joined(separator: separator).lowercased()
    }

    /// "site.tar.gz" keeps ".tar.gz".
    private static func split(_ name: String, isFolder: Bool) -> (stem: String, ext: String) {
        let (stem, ext) = Naming.split(name, isFolder: isFolder)
        guard !ext.isEmpty, stem.count > 4, stem.lowercased().hasSuffix(".tar") else { return (stem, ext) }
        return (String(stem.dropLast(4)), "\(stem.suffix(3)).\(ext)")
    }

    private static func text(_ date: Date, _ calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let day = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

/// The items of one batch rename and the names already in their folders, read once: a preview
/// for each key typed never touches the disk.
public struct RenameBatch: Sendable {
    public struct Line: Identifiable, Equatable, Sendable {
        public var id: URL { url }
        public let url: URL
        public let new: String
        public let problem: NameProblem?
        public var old: String { url.lastPathComponent }
        public var isChanged: Bool { new != old }
    }

    public let items: [FileItem]
    private let folders: [String]
    /// Names in each folder that aren't in the batch, in lowercase: Mac disks take "A" and "a" as the same name.
    private var others: [String: Set<String>] = [:]

    /// `items` in the order they're numbered.
    public init(_ items: [FileItem]) {
        self.items = items
        folders = items.map { $0.url.deletingLastPathComponent().path }
    }

    /// Reads the names already there. A folder that can't be read is checked by the disk itself, when renaming.
    public mutating func readFolders() {
        var own: [String: Set<String>] = [:]
        for (item, folder) in zip(items, folders) { own[folder, default: []].insert(item.url.lastPathComponent.lowercased()) }
        for (folder, names) in own {
            let all = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            others[folder] = Set(all.map { $0.lowercased() }).subtracting(names)
        }
    }

    /// Every item with its new name, and why it can't have it.
    public func preview(_ rules: RenameRules) -> [Line] {
        let names = items.enumerated().map { rules.name(for: $1, at: $0) }
        var uses: [String: [String: Int]] = [:]
        for (name, folder) in zip(names, folders) { uses[folder, default: [:]][name.lowercased(), default: 0] += 1 }
        return items.indices.map { index in
            let name = names[index], url = items[index].url
            var problem: NameProblem?
            if name != url.lastPathComponent {
                let key = name.lowercased(), folder = folders[index]
                problem = NameCheck.problem(with: name)
                    ?? (uses[folder]?[key] ?? 0 > 1 || others[folder]?.contains(key) == true ? .taken : nil)
            }
            return Line(url: url, new: name, problem: problem)
        }
    }

    /// Renames on disk. `moves` holds every step in order, so undoing them backwards restores the
    /// old names. Nothing is ever replaced: an item whose new name is taken after all keeps its own.
    public static func rename(_ lines: [Line]) -> (moves: [FileMove], failures: [(url: URL, error: any Error)]) {
        var moves: [FileMove] = []
        var failures: [(url: URL, error: any Error)] = []

        func move(_ from: URL, _ to: URL, for url: URL) -> Bool {
            do {
                try FileManager.default.moveItem(at: from, to: to)
                moves.append(FileMove(from: from, to: to))
                return true
            } catch {
                failures.append((url, error))
                return false
            }
        }
        func target(_ line: Line) -> URL { line.url.deletingLastPathComponent().appending(path: line.new) }
        func key(_ url: URL) -> String { url.path.lowercased() }

        // What's inside a folder first: its path changes when the folder is renamed.
        let jobs = lines.filter { $0.isChanged && $0.problem == nil }
            .map { (line: $0, depth: $0.url.pathComponents.count) }.sorted { $0.depth > $1.depth }.map(\.line)
        var waiting = Dictionary(jobs.map { (key($0.url), $0) }) { first, _ in first }
        for job in jobs where waiting[key(job.url)] != nil {
            // "1" → "2" waits for "2" → "3": follow who holds each new name, then start from the end.
            var chain: [Line] = []
            var next: Line? = job
            while let line = next {
                chain.append(line)
                waiting[key(line.url)] = nil
                next = waiting[key(target(line))]
            }
            // The last one wants the first one's name (they swap): the first steps aside meanwhile.
            guard chain.count > 1, let last = chain.last, key(target(last)) == key(job.url) else {
                for line in chain.reversed() { _ = move(line.url, target(line), for: line.url) }
                continue
            }
            let folder = job.url.deletingLastPathComponent()
            let aside = folder.appending(path: ".Kamiro-\(UUID().uuidString)")
            guard move(job.url, aside, for: job.url) else {
                // Its name stays taken: the others that wait for it fail too, and keep theirs.
                for line in chain.dropFirst().reversed() { _ = move(line.url, target(line), for: line.url) }
                continue
            }
            for line in chain.dropFirst().reversed() { _ = move(line.url, target(line), for: line.url) }
            if !move(aside, target(job), for: job.url) {
                _ = move(aside, folder.appending(path: Naming.free(job.old, in: folder)), for: job.url)
            }
        }
        return (moves, failures)
    }
}
