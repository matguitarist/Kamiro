import AppKit
import KamiroKit

/// The files on the pasteboard, and which of them were cut. Cut items draw dimmed until
/// they're pasted, Escape is pressed, or something else is copied.
/// Test runs use their own pasteboard, never the one people copy with.
@Observable
final class FileClipboard {
    static let shared = FileClipboard()

    let pasteboard: NSPasteboard = Store.isOverridden
        ? NSPasteboard(name: NSPasteboard.Name("com.mathieuares.kamiro.test")) : .general
    private(set) var cut: Set<URL> = []
    /// Goes up when the cut items change, so lists redraw their rows.
    private(set) var version = 0
    @ObservationIgnored private var cutChange = -1

    func put(_ urls: [URL], cut isCut: Bool) {
        FilePasteboard.write(urls, to: pasteboard)
        cutChange = pasteboard.changeCount
        cut = isCut ? Set(urls.map(\.canonical)) : []
        version += 1
    }

    var urls: [URL] { FilePasteboard.read(from: pasteboard) }
    var hasFiles: Bool { FilePasteboard.hasFiles(pasteboard) }

    /// Cut items count only while the pasteboard still holds them.
    var isCutActive: Bool { !cut.isEmpty && pasteboard.changeCount == cutChange }

    func isCut(_ url: URL) -> Bool { isCutActive && cut.contains(url) }

    func clearCut() {
        guard !cut.isEmpty else { return }
        cut = []
        version += 1
    }
}

/// One Undo stack for file changes in every window, like the Finder's. Trashing, deleting and
/// undoing run off the main thread: a server or a big folder can take a while.
enum FileUndo {
    static let manager = UndoManager()

    /// One action on the stack. Its change is known once the work on disk is done.
    private final class Step {
        var change = Task { FileChange.batch([]) }
    }

    /// What some work changed, and what it couldn't do.
    nonisolated struct Outcome: Sendable {
        var change = FileChange.batch([])
        /// "Couldn't delete /a/b: …", for the log.
        var problems: [String] = []
        /// Items on a disk without a Trash.
        var noTrash: [URL] = []
        /// Items a batch rename couldn't rename.
        var notRenamed: RenameFailure?

        mutating func failed(_ what: String, _ error: any Error) { problems.append("\(what): \(error.localizedDescription)") }
    }

    /// Where trashed items go: the real Trash, or /tmp/Kamiro-trash in test runs.
    static var trash: TrashCan {
        if let testTrash { return testTrash }
        return Store.isOverridden ? .folder(URL(filePath: "/tmp/Kamiro-trash")) : .system
    }

    /// The self-test and snapshots act as on a disk without a Trash.
    static var testTrash: TrashCan?

    // MARK: Work off the main thread

    private static var running: [UUID: Task<Void, Never>] = [:]
    private static var undoing: Task<Void, Never>?
    /// Items being trashed or deleted: a second Delete on them does nothing.
    private(set) static var inUse: Set<URL> = []

    /// True while something is trashed, deleted or undone. Quitting waits for it.
    static var isBusy: Bool { !running.isEmpty }

    /// Waits until the work started so far, and what follows it, is done.
    static func settle() async {
        while let next = running.values.first { await next.value }
    }

    /// Runs `body` off the main thread for `step`, then `then` on it. Work waits for an undo still
    /// going, and an undo (`alone`) for everything before it, so they never meet on the same files.
    private static func work(for step: Step, alone: Bool = false, _ body: @escaping @Sendable () async -> Outcome,
                             then: @escaping (Outcome) -> Void = { _ in }) {
        let before = alone ? Array(running.values) : [undoing].compactMap(\.self)
        let id = UUID()
        let result = Task {
            for other in before { await other.value }
            return await offMain(body)
        }
        let end = Task {
            let outcome = await result.value
            for problem in outcome.problems { Store.log.post(.error, problem, source: "Files") }
            if !outcome.problems.isEmpty { NSSound.beep() }
            then(outcome)
            if outcome.change.isEmpty {
                // Nothing to undo after all. Taken out before the undo manager has closed the event it
                // came in, the step would leave an Undo that does nothing.
                while manager.groupingLevel > 0 { try? await Task.sleep(for: .milliseconds(10)) }
                manager.removeAllActions(withTarget: step)
            }
            running[id] = nil
        }
        running[id] = end
        if alone { undoing = end }
        step.change = Task { await result.value.change }
    }

    @concurrent
    nonisolated private static func offMain(_ body: @Sendable () async -> Outcome) async -> Outcome { await body() }

    /// Trashes or deletes `urls`. With a `name` it can be undone, from the start: Undo waits for it.
    static func perform(_ name: String?, on urls: [URL], _ body: @escaping @Sendable () async -> Outcome, then: @escaping (Outcome) -> Void) {
        inUse.formUnion(urls)
        let step = Step()
        work(for: step, body) { outcome in
            inUse.subtract(urls)
            then(outcome)
        }
        if let name { register(step, name: name) }
    }

    // MARK: Undo

    static func record(_ change: FileChange, name: String) {
        guard !change.isEmpty else { return }
        let step = Step()
        step.change = Task { change }
        register(step, name: name)
    }

    private static func register(_ step: Step, name: String) {
        // The handler keeps the step: the manager doesn't hold its target.
        manager.registerUndo(withTarget: step) { _ in
            MainActor.assumeIsolated { reverse(step, name: name) }
        }
        manager.setActionName(name)
    }

    /// Undoes a step; registering its inverse while undoing makes it the Redo.
    private static func reverse(_ step: Step, name: String) {
        let trash = trash
        let earlier = step.change
        let inverse = Step()
        work(for: inverse, alone: true) {
            let change = await earlier.value
            var outcome = Outcome()
            var errors: [any Error] = []
            outcome.change = change.undo(trash: trash) { errors.append($0) }
            for error in errors { outcome.failed("Couldn't undo part of \(name)", error) }
            return outcome
        }
        register(inverse, name: name)
    }
}

extension BrowserModel {
    var canPaste: Bool { FileClipboard.shared.hasFiles && state == .ready && !isVirtual }

    /// The selection in list order.
    var orderedSelection: [URL] { items.filter { selection.contains($0.url) }.map(\.url) }

    // MARK: Cut, copy, paste (S-011)

    func cutSelection() {
        guard !selection.isEmpty, !selectionHasAppFolder else { return }
        FileClipboard.shared.put(orderedSelection, cut: true)
    }

    func copySelection() {
        guard !selection.isEmpty else { return }
        FileClipboard.shared.put(orderedSelection, cut: false)
    }

    /// Pastes here: cut items move, copied items copy, and ⌥⌘V (`move`) moves copied items.
    func paste(move: Bool = false) {
        let clipboard = FileClipboard.shared
        let urls = clipboard.urls
        guard !urls.isEmpty, state == .ready, !isVirtual else { return }
        let cutHere = clipboard.isCutActive && Set(urls).isSubset(of: clipboard.cut)
        transfer(move || cutHere ? .move : .copy, urls, into: folder)
        if move || cutHere { clipboard.clearCut() }
    }

    func transfer(_ kind: TransferKind, _ urls: [URL], into destination: URL) {
        TransferCenter.shared.start(kind, sources: urls, into: destination, browser: self)
    }

    /// A drop from the list, a crumb or the sidebar. ⌥ copies, ⌘ moves (S-018).
    @discardableResult
    func drop(_ urls: [URL], into destination: URL) -> Bool {
        let flags = NSEvent.modifierFlags
        let kind = DropRule.kind(sources: urls, destination: destination,
                                 option: flags.contains(.option), command: flags.contains(.command))
        guard !urls.isEmpty, destination.isFileURL, !DropRule.isNoOp(sources: urls, destination: destination, kind: kind) else { return false }
        transfer(kind, urls, into: destination)
        return true
    }

    // MARK: New items (S-015)

    func newFolder() {
        guard state == .ready, !isVirtual else { return }
        let url = folder.appending(path: Naming.untitled(String(localized: "untitled folder"), in: folder)).canonical
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            FileUndo.record(.made([url]), name: String(localized: "New Folder"))
            show([url], rename: true)
        } catch {
            fail("Couldn't make a folder in \(folder.path)", error)
        }
    }

    func newFile(_ template: FileTemplate) {
        guard state == .ready, !isVirtual else { return }
        do {
            let url = try template.make(in: folder, base: String(localized: "untitled"))
            FileUndo.record(.made([url]), name: String(localized: "New File"))
            show([url], rename: true)
        } catch {
            fail("Couldn't make a file in \(folder.path)", error)
        }
    }

    /// New File from Clipboard (S-044): text, JSON, a table as CSV, a link as .webloc, an image as PNG.
    var canMakeFromClipboard: Bool { state == .ready && !isVirtual && ClipboardFile.available(in: FileClipboard.shared.pasteboard) }

    func newFileFromClipboard() {
        guard state == .ready, !isVirtual else { return }
        guard let content = ClipboardFile.read(from: FileClipboard.shared.pasteboard) else { NSSound.beep(); return }
        do {
            let url = try content.make(in: folder, base: String(localized: "untitled"))
            FileUndo.record(.made([url]), name: String(localized: "New File from Clipboard"))
            show([url], rename: true)
        } catch {
            fail("Couldn't make a file from the clipboard in \(folder.path)", error)
        }
    }

    // MARK: Rename (S-014)

    func beginRename() {
        if selection.count > 1 { return beginRenamingItems() }
        guard let first = orderedSelection.first, !selectionHasAppFolder else { return }
        beginRename(first)
    }

    /// Renames `url` in place; the list waits for it to appear when it was just made.
    func beginRename(_ url: URL) {
        selection = [url.canonical]
        renameTarget = url.canonical
        renameToken += 1
    }

    /// Renames `url`; returns why it can't, or nil. `next` starts renaming that item after.
    @discardableResult
    func rename(_ url: URL, to newName: String, next: URL? = nil) -> String? {
        if let problem = NameCheck.problem(renaming: url, to: newName) { return problem.message(newName) }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != url.lastPathComponent else {
            if let next { beginRename(next) }
            return nil
        }
        let target = url.deletingLastPathComponent().appending(path: name).canonical
        do {
            try FileManager.default.moveItem(at: url, to: target)
            FileUndo.record(.moved([FileMove(from: url, to: target)]), name: String(localized: "Rename"))
            show([next ?? target], rename: next != nil)
            return nil
        } catch {
            fail("Couldn't rename \(url.path)", error)
            return error.localizedDescription
        }
    }

    /// A rename that changes the extension asks first (S-014).
    func askExtension(_ url: URL, newName: String, change: (old: String, new: String), next: URL?) {
        pendingExtension = ExtensionQuestion(url: url, newName: newName, old: change.old, new: change.new, next: next)
    }

    func answerExtension(use: Bool) {
        guard let question = pendingExtension else { return }
        pendingExtension = nil
        var name = question.newName
        if !use {
            // The new name with the old extension (or none, when it had none).
            let stem = question.new.isEmpty ? name : Naming.split(name).stem
            name = question.old.isEmpty ? stem : "\(stem).\(question.old)"
        }
        if let message = rename(question.url, to: name, next: question.next) {
            NSSound.beep()
            log.post(.warning, "Rename refused: \(message)", source: "Rename")
        }
    }

    // MARK: Trash and delete (S-016)

    func trashSelection() {
        let urls = orderedSelection.filter { !FileUndo.inUse.contains($0) }
        guard !urls.isEmpty, !selectionHasAppFolder else { return }
        let trash = FileUndo.trash
        FileUndo.perform(String(localized: "Move to Trash"), on: urls) {
            var outcome = FileUndo.Outcome()
            var moves: [FileMove] = []
            for url in urls {
                do {
                    moves.append(FileMove(from: url, to: try trash.put(url)))
                } catch is TrashCan.NoTrash {
                    outcome.noTrash.append(url)
                } catch {
                    outcome.failed("Couldn't move \(url.path) to the Trash", error)
                }
            }
            outcome.change = .trashed(moves)
            return outcome
        } then: { [weak self] outcome in
            guard let self else { return }
            refresh()
            // A server's share often has no Trash: offer to delete, like the Finder.
            if !outcome.noTrash.isEmpty {
                deleteHasNoTrash = true
                pendingDelete = outcome.noTrash
            }
        }
    }

    func askDeleteImmediately() {
        guard !selection.isEmpty, !selectionHasAppFolder else { return }
        deleteHasNoTrash = false
        pendingDelete = orderedSelection
    }

    /// Properties (⌘I, ⌥↩, S-026): a window per selected item, up to 10; the folder itself when
    /// nothing is selected.
    func showProperties() {
        let chosen = items.filter { selection.contains($0.url) }.map(\.url)
        if chosen.isEmpty, isVirtual { return }
        for url in (chosen.isEmpty ? [folder] : Array(chosen.prefix(10))) { openProperties?(url) }
    }

    /// Show Disk Usage (S-063): the one selected folder, or the folder on screen.
    var diskUsageTarget: URL? {
        let chosen = selectedItems
        if chosen.count == 1, chosen[0].isFolder, chosen[0].url.isFileURL { return chosen[0].url }
        if chosen.isEmpty, !isVirtual, folder.isFileURL, state == .ready { return folder }
        return nil
    }

    func showDiskUsage() {
        guard let url = diskUsageTarget else { NSSound.beep(); return }
        openDiskUsage?(url)
    }

    func deleteImmediately() {
        guard let asked = pendingDelete else { return }
        pendingDelete = nil
        let urls = asked.filter { !FileUndo.inUse.contains($0) }
        guard !urls.isEmpty else { return }
        let log = log
        FileUndo.perform(nil, on: urls) {
            var outcome = FileUndo.Outcome()
            for url in urls {
                do {
                    try FileManager.default.removeItem(at: url)
                    log.post(.info, "Deleted \(url.path)", source: "Delete")
                } catch {
                    outcome.failed("Couldn't delete \(url.path)", error)
                }
            }
            return outcome
        } then: { [weak self] _ in
            self?.refresh()
        }
    }

    // MARK: Conflicts (S-013)

    /// Asks in this window's conflict sheet; questions from several transfers wait in line. When
    /// this window has closed another one asks, and with none open both items are kept.
    func ask(_ conflict: Conflict, kind: TransferKind) async -> ConflictAnswer {
        guard let host = isOpen ? self : Self.open.first else { return ConflictAnswer(.keepBoth) }
        return await withCheckedContinuation { continuation in
            let id = UUID()
            host.conflicts.append(ConflictQuestion(id: id, conflict: conflict, kind: kind) { answer in
                for browser in Self.open { browser.conflicts.removeAll { $0.id == id } }
                continuation.resume(returning: answer)
            })
        }
    }

    // MARK: Helpers

    /// Reads the folder again with `urls` selected, then starts renaming the first one.
    func show(_ urls: [URL], rename: Bool = false) {
        reload(selecting: Set(urls))
        if rename, let first = urls.first { beginRename(first) }
    }

    func fail(_ what: String, _ error: any Error) {
        log.post(.error, "\(what): \(error.localizedDescription)", source: "Files")
        NSSound.beep()
    }
}

struct ExtensionQuestion: Equatable {
    let url: URL
    let newName: String
    let old: String
    let new: String
    let next: URL?

    var title: String {
        if new.isEmpty { return String(localized: "Are you sure you want to remove the extension “.\(old)”?") }
        if old.isEmpty { return String(localized: "Are you sure you want to add the extension “.\(new)” to the end of the name?") }
        return String(localized: "Are you sure you want to change the extension from “.\(old)” to “.\(new)”?")
    }

    var useTitle: String {
        if new.isEmpty { return String(localized: "Remove") }
        if old.isEmpty { return String(localized: "Add") }
        return String(localized: "Use .\(new)")
    }

    var keepTitle: String {
        old.isEmpty ? String(localized: "Don’t Add") : String(localized: "Keep .\(old)")
    }
}

extension NameProblem {
    func message(_ name: String) -> String {
        switch self {
        case .empty: String(localized: "Give the item a name.")
        case .colon: String(localized: "Names can’t contain “:”.")
        case .slash: String(localized: "Names can’t contain “/”.")
        case .tooLong: String(localized: "This name is too long.")
        case .taken: String(localized: "The name “\(name)” is already taken. Choose a different name.")
        }
    }
}

extension FileTemplate {
    var title: String {
        switch id {
        case "empty": String(localized: "Empty File")
        case "text": String(localized: "Text")
        case "rtf": String(localized: "Rich Text")
        case "markdown": String(localized: "Markdown")
        case "shell": String(localized: "Shell Script")
        default: ext.uppercased() == "JS" ? "JavaScript" : ext.uppercased() == "TS" ? "TypeScript"
            : ext.uppercased() == "PY" ? "Python" : ext.uppercased() == "SWIFT" ? "Swift" : ext.uppercased()
        }
    }
}

extension FileTemplate.Group {
    var title: String {
        switch self {
        case .basic: String(localized: "Basic")
        case .data: String(localized: "Data")
        case .web: String(localized: "Web")
        case .code: String(localized: "Code")
        }
    }
}
