import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// What a tile in the disk usage map holds (S-063), for its color.
public enum DiskCategory: String, CaseIterable, Sendable {
    case folder, pictures, movies, music, documents, apps, archives, code, other, smaller

    /// A file's category from its type; a package by what it is (an app, a photo library…).
    public static func of(_ url: URL, isPackage: Bool = false) -> DiskCategory {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return isPackage ? .documents : .other }
        if type.conforms(to: .application) || type.conforms(to: .applicationBundle) { return .apps }
        if type.conforms(to: .image) { return .pictures }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .movies }
        if type.conforms(to: .audio) { return .music }
        if type.conforms(to: .archive) || type.conforms(to: .diskImage) { return .archives }
        if type.conforms(to: .sourceCode) || type.conforms(to: .script) || type.conforms(to: .json)
            || type.conforms(to: .xml) { return .code }
        if type.conforms(to: .text) || type.conforms(to: .pdf) || type.conforms(to: .presentation)
            || type.conforms(to: .spreadsheet) || type.conforms(to: .content) || isPackage { return .documents }
        return .other
    }
}

/// One item in the disk usage map: a folder with what's inside it, a file, or a folder's
/// smallest files folded into one tile. Built once by DiskUsage.scan and never changed.
public struct DiskNode: Identifiable, Sendable {
    /// Where it is; for the smaller-items tile, the folder it's in. Text, not a URL: a map has a
    /// node for nearly every file, and making a URL costs more than reading the file's size.
    private let path: String
    public let name: String
    /// Size on disk, as FolderSize counts it.
    public let size: Int64
    /// Files and folders inside, at every depth; for the smaller-items tile, how many it holds.
    public let items: Int
    public let category: DiskCategory
    /// Biggest first. Empty for files, packages, and the smaller-items tile.
    public let children: [DiskNode]

    public var id: String { category == .smaller ? path + "/\u{0}smaller" : path }
    public var url: URL { URL(filePath: path, directoryHint: .notDirectory) }
    public var isFolder: Bool { category == .folder }
    public var isSmallerItems: Bool { category == .smaller }

    public init(url: URL, name: String, size: Int64, items: Int = 0, category: DiskCategory, children: [DiskNode] = []) {
        self.init(path: url.path, name: name, size: size, items: items, category: category, children: children)
    }

    init(path: String, name: String, size: Int64, items: Int = 0, category: DiskCategory, children: [DiskNode] = []) {
        self.path = path
        self.name = name
        self.size = size
        self.items = items
        self.category = category
        self.children = children
    }

    /// The node with this id, at any depth, and the folders on the way to it (self first).
    public func path(to id: String) -> [DiskNode]? {
        if self.id == id { return [self] }
        guard isFolder, id.hasPrefix(self.id == "/" ? "/" : self.id + "/") else { return nil }
        for child in children {
            if let rest = child.path(to: id) { return [self] + rest }
        }
        return nil
    }
}

/// Measures a folder for the disk usage map (S-063): the same count as FolderSize (allocated
/// size, hard links once, hidden files, other apps' containers left out), kept as a tree.
/// Stays on the folder's own disk, and keeps a folder's \(keptFiles) biggest files: the rest
/// become one "smaller items" tile, so a folder of a million files doesn't fill memory.
public enum DiskUsage {
    public static let keptFiles = 200

    public struct Progress: Sendable, Equatable {
        public var items = 0
        public var bytes: Int64 = 0
        public init(items: Int = 0, bytes: Int64 = 0) {
            self.items = items
            self.bytes = bytes
        }
    }

    /// Throws FolderError.denied when the folder can't be read, CancellationError when its task stops.
    /// `progress` is called now and then from the scanning thread.
    public static func scan(_ folder: URL, keep: Int = keptFiles,
                            progress: @escaping @Sendable (Progress) -> Void = { _ in }) throws -> DiskNode {
        let rootURL: URL
        if let resolution = Symlink.resolve(folder) {
            switch resolution {
            case .target(let resolved, _): rootURL = resolved
            case .broken(let raw): throw FolderError.brokenSymlink(target: raw)
            case .loop: throw FolderError.symlinkLoop
            }
        } else {
            rootURL = folder
        }
        var walker = Walker(keep: keep, progress: progress)
        let root = try walker.walk(rootURL.canonical.path, name: FileManager.default.displayName(atPath: folder.path))
        progress(walker.done)
        return root
    }

    /// Walks the tree with fts, as FolderSize does: one system call an item, where reading the
    /// same facts through URLs took twice as long as the count itself.
    private struct Walker {
        /// A folder being read: what was found directly inside it so far.
        private struct Level {
            let path: String
            let name: String
            /// Inside an app or another package, which shows as one tile: only the total counts.
            var isPackage = false
            var bytes: Int64 = 0
            var items = 0
            var folders: [DiskNode] = []
            var packages: [DiskNode] = []
            var files: [(name: String, size: Int64)] = []
        }

        let keep: Int
        let progress: @Sendable (Progress) -> Void
        var done = Progress()
        private var linked: Set<ino_t> = []
        private var sinceReport = 0
        /// Each extension's category: a folder of a million photos asks for .jpg once.
        private var categories: [String: DiskCategory] = [:]

        init(keep: Int, progress: @escaping @Sendable (Progress) -> Void) {
            self.keep = keep
            self.progress = progress
        }

        mutating func walk(_ root: String, name: String) throws -> DiskNode {
            guard let start = strdup(root) else { throw FolderError.denied }
            defer { free(start) }
            var paths: [UnsafeMutablePointer<CChar>?] = [start, nil]
            guard let fts = paths.withUnsafeMutableBufferPointer({ fts_open($0.baseAddress!, FTS_PHYSICAL | FTS_NOCHDIR, nil) })
            else { throw FolderError.denied }
            defer { fts_close(fts) }
            var disk: dev_t?
            // The folders from the root to the one being read.
            var levels: [Level] = []
            while let entry = fts_read(fts) {
                if Task.isCancelled { throw CancellationError() }
                let depth = Int(entry.pointee.fts_level)
                switch Int32(entry.pointee.fts_info) {
                case FTS_D where depth == 0:
                    disk = entry.pointee.fts_statp?.pointee.st_dev
                    levels = [Level(path: root, name: name)]
                case FTS_D:
                    let name = Self.name(of: entry)
                    let path = levels[depth - 1].path == "/" ? "/" + name : levels[depth - 1].path + "/" + name
                    count(in: &levels[depth - 1])
                    // Another disk mounted inside, or other apps' data: left out, as FolderSize does.
                    if entry.pointee.fts_statp?.pointee.st_dev != disk || FolderSize.skipped.contains(path) {
                        _ = fts_set(fts, entry, FTS_SKIP)
                    } else {
                        levels.append(Level(path: path, name: name, isPackage: levels[depth - 1].isPackage || Self.isPackage(path)))
                    }
                case FTS_DNR where depth == 0, FTS_NS where depth == 0, FTS_ERR where depth == 0:
                    throw FolderError.denied
                case FTS_DP, FTS_DNR:
                    // A folder left out ends here too, without a level of its own.
                    guard levels.count == depth + 1 else { continue }
                    let level = levels.removeLast()
                    guard depth > 0 else { return node(for: level) }
                    levels[depth - 1].items += level.items
                    if levels[depth - 1].isPackage {
                        levels[depth - 1].bytes += level.bytes
                    } else if level.isPackage {
                        levels[depth - 1].packages.append(DiskNode(
                            path: level.path, name: level.name, size: level.bytes, items: level.items,
                            category: DiskCategory.of(URL(filePath: level.path, directoryHint: .notDirectory), isPackage: true)))
                    } else {
                        levels[depth - 1].folders.append(node(for: level))
                    }
                case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                    guard depth > 0 else { throw FolderError.denied }
                    count(in: &levels[depth - 1])
                    var size: Int64 = 0
                    if Int32(entry.pointee.fts_info) == FTS_F, let facts = entry.pointee.fts_statp {
                        if facts.pointee.st_nlink > 1, !linked.insert(facts.pointee.st_ino).inserted { continue }
                        size = Int64(facts.pointee.st_blocks) * 512
                    }
                    done.bytes += size
                    if levels[depth - 1].isPackage {
                        levels[depth - 1].bytes += size
                    } else {
                        levels[depth - 1].files.append((Self.name(of: entry), size))
                    }
                default:
                    continue
                }
            }
            throw FolderError.denied
        }

        /// The finished folder: its biggest files as they are, the rest as one tile.
        private mutating func node(for level: Level) -> DiskNode {
            var level = level
            // Packages count among the files kept, as they show like files.
            level.files.sort { $0.size > $1.size }
            var kept = level.files.prefix(keep + 1 + level.packages.count).map { file in
                DiskNode(path: level.path == "/" ? "/" + file.name : level.path + "/" + file.name, name: file.name, size: file.size,
                         category: category(of: file.name))
            }
            if !level.packages.isEmpty { kept = (level.packages + kept).sorted { $0.size > $1.size } }
            let total = level.files.count + level.packages.count
            if total > keep + 1 {
                kept = Array(kept.prefix(keep))
                let all = level.files.reduce(0) { $0 + $1.size } + level.packages.reduce(0) { $0 + $1.size }
                kept.append(DiskNode(path: level.path, name: "", size: all - kept.reduce(0) { $0 + $1.size }, items: total - keep,
                                     category: .smaller))
            }
            let children = (level.folders + kept).sorted { $0.size > $1.size }
            return DiskNode(path: level.path, name: level.name, size: children.reduce(0) { $0 + $1.size }, items: level.items,
                            category: .folder, children: children)
        }

        private mutating func category(of name: String) -> DiskCategory {
            guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return .other }
            let ending = String(name[dot...])
            if let known = categories[ending] { return known }
            let found = DiskCategory.of(URL(filePath: "/x" + ending, directoryHint: .notDirectory))
            categories[ending] = found
            return found
        }

        /// The entry's own name: the end of its path.
        private static func name(of entry: UnsafeMutablePointer<FTSENT>) -> String {
            let length = Int(entry.pointee.fts_namelen)
            let start = entry.pointee.fts_path.advanced(by: Int(entry.pointee.fts_pathlen) - length)
            return String(decoding: UnsafeRawBufferPointer(start: start, count: length), as: UTF8.self)
        }

        private static func isPackage(_ path: String) -> Bool {
            (try? URL(filePath: path, directoryHint: .isDirectory).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        }

        private mutating func count(in level: inout Level) {
            level.items += 1
            done.items += 1
            sinceReport += 1
            if sinceReport >= 2_000 {
                sinceReport = 0
                progress(done)
            }
        }
    }
}

/// A tile of the map, in the view's points.
public struct DiskTile: Sendable {
    public let node: DiskNode
    public let rect: CGRect
    /// 0 for the shown folder's own items, 1 inside them, and so on.
    public let depth: Int
    /// A folder drawn with its items inside it, under a title strip.
    public let isOpen: Bool
}

/// Squarified treemap (Bruls, Huizing and van Wijk): tiles in proportion to their sizes,
/// as close to square as the order allows.
public enum Treemap {
    /// One rect per size, in the same order. Sizes of zero or less get an empty rect.
    public static func layout(_ sizes: [Double], in bounds: CGRect) -> [CGRect] {
        var result = Array(repeating: CGRect.zero, count: sizes.count)
        let total = sizes.reduce(0) { $0 + max($1, 0) }
        guard total > 0, bounds.width > 0, bounds.height > 0 else { return result }
        let scale = Double(bounds.width * bounds.height) / total
        let order = sizes.indices.filter { sizes[$0] > 0 }.sorted { sizes[$0] > sizes[$1] }
        var rest = bounds
        var row: [Int] = []
        var rowArea = 0.0
        func area(_ index: Int) -> Double { sizes[index] * scale }
        func worst(_ sum: Double, _ smallest: Double, _ largest: Double, side: Double) -> Double {
            let side2 = side * side, sum2 = sum * sum
            return max(side2 * largest / sum2, sum2 / (side2 * smallest))
        }
        func place(last: Bool) {
            guard !row.isEmpty else { return }
            let horizontal = rest.width >= rest.height
            // The row runs along the short side; the last row takes what's left exactly.
            let thickness = last ? (horizontal ? rest.width : rest.height)
                : CGFloat(rowArea / Double(horizontal ? rest.height : rest.width))
            var offset: CGFloat = 0
            let length = horizontal ? rest.height : rest.width
            for (n, index) in row.enumerated() {
                let span = n == row.count - 1 ? length - offset : CGFloat(area(index) / rowArea) * length
                result[index] = horizontal
                    ? CGRect(x: rest.minX, y: rest.minY + offset, width: thickness, height: span)
                    : CGRect(x: rest.minX + offset, y: rest.minY, width: span, height: thickness)
                offset += span
            }
            if horizontal {
                rest = CGRect(x: rest.minX + thickness, y: rest.minY, width: max(rest.width - thickness, 0), height: rest.height)
            } else {
                rest = CGRect(x: rest.minX, y: rest.minY + thickness, width: rest.width, height: max(rest.height - thickness, 0))
            }
            row = []
            rowArea = 0
        }
        var i = 0
        while i < order.count {
            let index = order[i]
            let side = Double(min(rest.width, rest.height))
            let next = area(index)
            if row.isEmpty {
                row = [index]
                rowArea = next
                i += 1
                continue
            }
            // Sorted biggest first: the row's largest is its first, its smallest the newcomer.
            let largest = area(row[0]), smallest = area(row[row.count - 1])
            if worst(rowArea + next, next, largest, side: side) <= worst(rowArea, smallest, largest, side: side) {
                row.append(index)
                rowArea += next
                i += 1
            } else {
                place(last: false)
            }
        }
        place(last: true)
        return result
    }

    /// The tiles for a folder's items in `bounds`, folders opened up to `depth` levels when
    /// there's room, a `header`-tall title strip on each open folder. Tiles under `minimum`
    /// points on a side are left out.
    public static func tiles(for folder: DiskNode, in bounds: CGRect, depth: Int = 3, header: CGFloat = 16,
                             inset: CGFloat = 2, minimum: CGFloat = 2) -> [DiskTile] {
        var out: [DiskTile] = []
        func add(_ node: DiskNode, children: [DiskNode], in box: CGRect, level: Int) {
            let rects = layout(children.map { Double($0.size) }, in: box)
            for (child, rect) in zip(children, rects) where rect.width >= minimum && rect.height >= minimum {
                let roomy = rect.width >= 40 && rect.height >= header + 20
                let open = child.isFolder && !child.children.isEmpty && level + 1 < depth && roomy
                out.append(DiskTile(node: child, rect: rect, depth: level, isOpen: open))
                if open {
                    let inner = CGRect(x: rect.minX + inset, y: rect.minY + header, width: rect.width - inset * 2,
                                       height: rect.height - header - inset)
                    add(child, children: child.children, in: inner, level: level + 1)
                }
            }
        }
        add(folder, children: folder.children, in: bounds, level: 0)
        return out
    }
}
