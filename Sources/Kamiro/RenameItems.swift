import AppKit
import KamiroKit
import SwiftUI

// MARK: - Rename several items (S-064)

/// The Rename Items sheet's rules, and what they make of each name.
@Observable
final class RenameSession: Identifiable {
    private(set) var lines: [RenameBatch.Line] = []
    /// The names already in the folders are read: until then a taken name can't be seen.
    private(set) var isReady = false
    var rules = RenameRules() {
        didSet {
            guard rules != oldValue else { return }
            // One new name for several items needs a number to tell them apart.
            if oldValue.name.isEmpty, !rules.name.isEmpty, rules.number == .none {
                rules.number = .after
                numberedByName = true
            } else if !oldValue.name.isEmpty, rules.name.isEmpty, numberedByName {
                rules.number = .none
                numberedByName = false
            }
            preview()
        }
    }
    @ObservationIgnored private var numberedByName = false
    @ObservationIgnored private var batch: RenameBatch

    init(_ items: [FileItem]) {
        batch = RenameBatch(items)
        preview()
    }

    var changes: Int { lines.count { $0.isChanged } }
    var firstProblem: RenameBatch.Line? { lines.first { $0.problem != nil } }
    var canRename: Bool { isReady && changes > 0 && firstProblem == nil }

    func readFolders() async {
        let batch = batch
        self.batch = await Self.reading(batch)
        isReady = true
        preview()
    }

    @concurrent
    nonisolated private static func reading(_ batch: RenameBatch) async -> RenameBatch {
        var batch = batch
        batch.readFolders()
        return batch
    }

    private func preview() { lines = batch.preview(rules) }
}

/// Items a batch rename left with their old names, and why the first one was.
nonisolated struct RenameFailure: Equatable, Sendable {
    let count: Int
    let message: String
}

extension BrowserModel {
    /// "Rename", or "Rename 3 Items…" for the sheet.
    var renameTitle: String {
        selection.count > 1 ? String(localized: "Rename \(selection.count) Items…") : String(localized: "Rename")
    }

    /// Opens the sheet for the selected items, numbered in the list's order.
    func beginRenamingItems() {
        let chosen = selectedItems.filter { $0.url.isFileURL && !FileUndo.inUse.contains($0.url) }
        guard chosen.count > 1, !selectionHasAppFolder else { return }
        renaming = RenameSession(chosen)
    }

    /// The sheet's Rename: one Undo puts every name back.
    func rename(_ session: RenameSession) {
        guard session.canRename else { return }
        renaming = nil
        let lines = session.lines
        FileUndo.perform(String(localized: "Rename"), on: lines.map(\.url)) {
            var outcome = FileUndo.Outcome()
            let done = RenameBatch.rename(lines)
            outcome.change = .moved(done.moves)
            for failure in done.failures { outcome.failed("Couldn't rename \(failure.url.path)", failure.error) }
            if let first = done.failures.first {
                outcome.notRenamed = RenameFailure(count: Set(done.failures.map(\.url)).count, message: first.error.localizedDescription)
            }
            return outcome
        } then: { [weak self] outcome in
            guard let self else { return }
            renameFailure = outcome.notRenamed
            guard case .moved(let moves) = outcome.change else { return }
            // Items the rules left alone, or that couldn't be renamed, stay selected under their old names.
            let made = Set(moves.map(\.to))
            show(lines.map { line in
                let target = line.url.deletingLastPathComponent().appending(path: line.new).canonical
                return made.contains(target) ? target : line.url
            })
        }
    }
}

/// The rules on top, every item's new name below, updated for each key typed.
struct RenameItemsSheet: View {
    @Bindable var session: RenameSession
    let rename: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            Text("Rename \(session.lines.count) Items")
                .font(.headline)
            rules
            Table(session.lines) {
                TableColumn("Current Name") { line in
                    Text(verbatim: line.old)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(Text(verbatim: line.old))
                }
                TableColumn("New Name") { line in NewName(line: line) }
            }
            .tableStyle(.bordered)
            .frame(height: 220)
            HStack(spacing: Space.lg) {
                // Two lines high from the start: the sheet doesn't grow when a problem shows.
                status
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                HStack(spacing: Space.sm) {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Rename", action: rename)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!session.canRename)
                }
            }
        }
        .padding(Space.xl)
        .frame(width: 600)
        .task { await session.readFolders() }
    }

    private var rules: some View {
        Form {
            LabeledContent("New Name:") {
                TextField("New Name", text: $session.rules.name, prompt: Text("Keep the current names"))
                    .labelsHidden()
            }
            LabeledContent("Find:") {
                HStack(spacing: Space.sm) {
                    TextField("Find", text: $session.rules.find, prompt: Text("Text in the names"))
                    Text("Replace with:")
                    TextField("Replace with", text: $session.rules.replacement, prompt: Text("Nothing"))
                }
                .labelsHidden()
            }
            // A new name leaves nothing to find.
            .disabled(!session.rules.name.isEmpty)
            LabeledContent("Add:") {
                HStack(spacing: Space.sm) {
                    TextField("Text before the name", text: $session.rules.before, prompt: Text("Before the name"))
                    TextField("Text after the name", text: $session.rules.after, prompt: Text("After the name"))
                }
                .labelsHidden()
            }
            Picker("Case:", selection: $session.rules.letters) {
                Text("Keep As Is").tag(RenameRules.Letters.same)
                Divider()
                Text("lowercase").tag(RenameRules.Letters.lower)
                Text("UPPERCASE").tag(RenameRules.Letters.upper)
                Text("Title Case").tag(RenameRules.Letters.title)
                Text(verbatim: "kebab-case").tag(RenameRules.Letters.kebab)
                Text(verbatim: "snake_case").tag(RenameRules.Letters.snake)
            }
            .fixedSize()
            Picker("Date:", selection: $session.rules.stamp) {
                Text("No Date").tag(RenameRules.Stamp.none)
                Divider()
                Text("Date Created").tag(RenameRules.Stamp.created)
                Text("Date Modified").tag(RenameRules.Stamp.modified)
            }
            .fixedSize()
            LabeledContent("Number:") {
                HStack(spacing: Space.sm) {
                    Picker("Number", selection: $session.rules.number) {
                        Text("None").tag(RenameRules.Place.none)
                        Divider()
                        Text("Before the Name").tag(RenameRules.Place.before)
                        Text("After the Name").tag(RenameRules.Place.after)
                    }
                    .fixedSize()
                    if session.rules.number != .none {
                        Text("Start at:")
                        TextField("Start at", value: $session.rules.start, format: .number.grouping(.never))
                            .frame(width: 48)
                        Picker("Digits", selection: $session.rules.digits) {
                            Text(verbatim: "1, 2, 3").tag(1)
                            Text(verbatim: "01, 02, 03").tag(2)
                            Text(verbatim: "001, 002, 003").tag(3)
                            Text(verbatim: "0001, 0002, 0003").tag(4)
                        }
                        .fixedSize()
                    }
                }
                .labelsHidden()
            }
        }
        .formStyle(.columns)
        .textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var status: some View {
        if let line = session.firstProblem, let problem = line.problem {
            Label(problem.message(line.new), systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .lineLimit(2)
        } else if session.changes == 0 {
            Text("No name changes yet. Extensions stay as they are.")
                .foregroundStyle(.secondary)
        } else {
            Text("\(session.changes) names will change")
                .foregroundStyle(.secondary)
        }
    }
}

/// A new name in the preview: dimmed when it stays the same, red with its reason when it can't be used.
private struct NewName: View {
    let line: RenameBatch.Line

    var body: some View {
        HStack(spacing: Space.xs) {
            if line.problem != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .accessibilityLabel(Text(verbatim: reason))
            }
            Text(verbatim: line.new)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(line.problem != nil ? AnyShapeStyle(.red) : line.isChanged ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .help(Text(verbatim: line.problem == nil ? line.new : reason))
    }

    private var reason: String { line.problem?.message(line.new) ?? "" }
}
