import Foundation
import KamiroKit

/// The sizes of a folder's subfolders and packages (S-023), measured one at a time off the
/// main thread. Starting on another folder stops the measuring; an FSEvents watch on the tree
/// measures a subfolder again when something inside it changes.
@MainActor @Observable
final class FolderSizes {
    /// Sizes measured so far; folders not in it show "—".
    private(set) var sizes: [URL: Int64] = [:]
    /// Goes up as sizes arrive, so the list redraws its Size column.
    private(set) var version = 0
    var isMeasuring: Bool { task != nil }
    /// Called after each new size.
    @ObservationIgnored var arrived: () -> Void = {}

    @ObservationIgnored private var folder: URL?
    @ObservationIgnored private var items: () -> [FileItem] = { [] }
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var waiting: [URL] = []
    @ObservationIgnored private var waitingSet: Set<URL> = []
    @ObservationIgnored private var watcher: TreeWatcher?
    /// When each folder was last measured and how long that took, to space out measuring it again.
    @ObservationIgnored private var lastRun: [URL: (end: ContinuousClock.Instant, took: Duration)] = [:]
    @ObservationIgnored private var measuring: URL?
    @ObservationIgnored private var rechecks: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastPublish: ContinuousClock.Instant?
    @ObservationIgnored private var dirty = false

    /// Forgets the old folder's sizes and watches `folder`; `items` gives what's on screen.
    func start(in folder: URL, items: @escaping () -> [FileItem]) {
        task?.cancel()
        task = nil
        waiting = []
        waitingSet = []
        rechecks.values.forEach { $0.cancel() }
        rechecks = [:]
        lastRun = [:]
        lastPublish = nil
        dirty = false
        sizes = [:]
        version += 1
        self.folder = folder
        self.items = items
        watcher = folder.isFileURL ? TreeWatcher(folder: folder) { [weak self] paths in
            Task { @MainActor in self?.changed(paths) }
        } : nil
    }

    /// Adds folders to the queue.
    func measure(_ urls: [URL]) {
        for url in urls where waitingSet.insert(url).inserted {
            waiting.append(url)
        }
        guard task == nil, !waiting.isEmpty, let folder else { return }
        run += 1
        let current = run
        task = Task(priority: .utility) { [weak self] in
            defer {
                if let self, self.run == current {
                    if self.dirty { self.publish() }
                    self.task = nil
                    self.measuring = nil
                }
            }
            while let self, !Task.isCancelled, !waiting.isEmpty {
                let next = waiting.removeFirst()
                waitingSet.remove(next)
                measuring = next
                let started = ContinuousClock.now
                let measured = await Self.size(of: next)
                guard !Task.isCancelled, self.folder == folder else { break }
                let now = ContinuousClock.now
                lastRun[next] = (now, now - started)
                measuring = nil
                // A folder that can't be read keeps its "—".
                guard case .success(let size) = measured else { continue }
                sizes[next] = size
                dirty = true
                // Coalesce rapid size arrivals so a folder with many small subfolders doesn't
                // redraw the table hundreds of times a second.
                if waiting.isEmpty || lastPublish.map({ now - $0 >= .milliseconds(100) }) ?? true {
                    publish(at: now)
                }
            }
        }
    }

    private func publish(at now: ContinuousClock.Instant = .now) {
        dirty = false
        lastPublish = now
        version += 1
        arrived()
    }

    @concurrent
    nonisolated private static func size(of url: URL) async -> Result<Int64, any Error> {
        Result { try FolderSize.measure(url) }
    }

    /// Something changed inside a subfolder: measure that subfolder again.
    private func changed(_ paths: [String]) {
        guard let watcher else { return }
        let names = Set(paths.compactMap(watcher.child(holding:)))
        let changed = items().filter { ($0.isFolder || $0.isPackage) && !$0.isSymbolicLink && names.contains($0.name) }.map(\.url)
        for url in changed where !waitingSet.contains(url) && rechecks[url] == nil {
            // Being measured, or measured a moment ago: measure it again after a pause.
            let wait: Duration
            if url == measuring {
                wait = .seconds(2)
            } else if let last = lastRun[url] {
                wait = FolderSize.recheckDelay(after: last.took) - (ContinuousClock.now - last.end)
            } else {
                wait = .zero
            }
            guard wait > .zero else { measure([url]); continue }
            rechecks[url] = Task { [weak self] in
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self else { return }
                rechecks[url] = nil
                measure([url])
            }
        }
    }
}
