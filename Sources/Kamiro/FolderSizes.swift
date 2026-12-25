import Foundation
import KamiroKit

/// The sizes of a folder's subfolders and packages (S-023), measured a few at a time off the
/// main thread. Starting on another folder stops the measuring; an FSEvents watch on the tree
/// measures a subfolder again when something inside it changes.
@MainActor @Observable
final class FolderSizes {
    /// Sizes measured so far; folders not in it show "—".
    private(set) var sizes: [URL: Int64] = [:]
    /// Goes up as sizes arrive, so the list redraws its Size column.
    private(set) var version = 0
    var isMeasuring: Bool { !measuring.isEmpty || !waiting.isEmpty }
    /// Called after each new size.
    @ObservationIgnored var arrived: () -> Void = {}

    /// How many folders are measured at once: four took less than half the time of one by one.
    private static let width = 4
    /// Sizes from earlier visits, for every window.
    private static var memory = SizeMemory()

    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var items: () -> [FileItem] = { [] }
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var waiting: [URL] = []
    @ObservationIgnored private var waitingSet: Set<URL> = []
    @ObservationIgnored private var measuring: [URL: Task<Void, Never>] = [:]
    /// Sizes from an earlier visit, shown until they're measured again.
    @ObservationIgnored private var remembered: Set<URL> = []
    @ObservationIgnored private var watcher: TreeWatcher?
    /// When each folder was last measured and how long that took, to space out measuring it again.
    @ObservationIgnored private var lastRun: [URL: (end: ContinuousClock.Instant, took: Duration)] = [:]
    @ObservationIgnored private var rechecks: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastPublish: ContinuousClock.Instant?
    @ObservationIgnored private var dirty = false

    /// Shows what's known from an earlier visit and watches `folder`; `items` gives what's on screen.
    func start(in folder: URL, items: @escaping () -> [FileItem]) {
        run += 1
        measuring.values.forEach { $0.cancel() }
        measuring = [:]
        waiting = []
        waitingSet = []
        rechecks.values.forEach { $0.cancel() }
        rechecks = [:]
        lastRun = [:]
        lastPublish = nil
        dirty = false
        sizes = Self.memory.sizes(in: folder)
        remembered = Set(sizes.keys)
        version += 1
        self.folder = folder
        self.items = items
        watcher = folder.isFileURL ? TreeWatcher(folder: folder) { [weak self] paths in
            Task { @MainActor in self?.changed(paths) }
        } : nil
    }

    /// Measures the folders of the list just read that have no size from this visit, those
    /// without any size first.
    func measureMissing(_ urls: [URL]) {
        let missing = urls.filter { measuring[$0] == nil && (sizes[$0] == nil || remembered.contains($0)) }
        measure(missing.filter { !remembered.contains($0) } + missing.filter(remembered.contains))
    }

    /// Adds folders to the queue.
    func measure(_ urls: [URL]) {
        for url in urls where waitingSet.insert(url).inserted {
            waiting.append(url)
        }
        startWaiting()
    }

    private func startWaiting() {
        let current = run
        while measuring.count < Self.width, !waiting.isEmpty {
            let next = waiting.removeFirst()
            waitingSet.remove(next)
            guard measuring[next] == nil else { continue }
            measuring[next] = Task(priority: .utility) { [weak self] in
                let started = ContinuousClock.now
                let size = try? await FolderSize.measureInBackground(next)
                guard !Task.isCancelled, let self, run == current else { return }
                measured(next, size: size, started: started)
            }
        }
    }

    /// `size` is nil for a folder that can't be read: it shows "—".
    private func measured(_ url: URL, size: Int64?, started: ContinuousClock.Instant) {
        let now = ContinuousClock.now
        measuring[url] = nil
        remembered.remove(url)
        lastRun[url] = (now, now - started)
        if let folder { Self.memory.set(size, of: url, in: folder) }
        if sizes[url] != size {
            sizes[url] = size
            dirty = true
        }
        startWaiting()
        // Coalesce rapid size arrivals so a folder with many small subfolders doesn't
        // redraw the table hundreds of times a second.
        if dirty, waiting.isEmpty || lastPublish.map({ now - $0 >= .milliseconds(100) }) ?? true {
            publish(at: now)
        }
    }

    private func publish(at now: ContinuousClock.Instant = .now) {
        dirty = false
        lastPublish = now
        version += 1
        arrived()
    }

    /// Something changed inside a subfolder: measure that subfolder again.
    private func changed(_ paths: [String]) {
        guard let watcher else { return }
        let names = Set(paths.compactMap(watcher.child(holding:)))
        let changed = items().filter { ($0.isFolder || $0.isPackage) && !$0.isSymbolicLink && names.contains($0.name) }.map(\.url)
        for url in changed where !waitingSet.contains(url) && rechecks[url] == nil {
            // Being measured, or measured a moment ago: measure it again after a pause.
            let wait: Duration
            if measuring[url] != nil {
                wait = .seconds(2)
            } else if let last = lastRun[url] {
                wait = FolderSize.recheckDelay(after: last.took) - (ContinuousClock.now - last.end)
            } else {
                wait = .zero
            }
            guard wait > .zero else { measure([url]); continue }
            rechecks[url] = Task { [weak self] in
                try? await Task.sleep(for: wait)
                // Still being measured: what changed may not be in that count.
                while !Task.isCancelled, self?.measuring[url] != nil { try? await Task.sleep(for: .seconds(2)) }
                guard !Task.isCancelled, let self else { return }
                rechecks[url] = nil
                measure([url])
            }
        }
    }
}
