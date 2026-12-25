import Foundation
@testable import KamiroKit
import Testing

private func item(_ path: String, folder: Bool = false, created: Date? = nil) -> FileItem {
    FileItem(url: URL(filePath: path), name: URL(filePath: path).lastPathComponent, isFolder: folder, created: created)
}

private func names(_ paths: [String], _ change: (inout RenameRules) -> Void) -> [String] {
    var rules = RenameRules()
    change(&rules)
    return RenameBatch(paths.map { item("/tmp/x/" + $0) }).preview(rules).map(\.new)
}

/// A folder in /tmp with one file per name, each holding its own name.
private func folder(_ names: [String]) throws -> URL {
    let dir = URL(filePath: "/tmp/KamiroRename-\(UUID().uuidString)").canonical
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    for name in names { try Data(name.utf8).write(to: dir.appending(path: name)) }
    return dir
}

/// Each file's name now and the one it had.
private func contents(_ dir: URL) throws -> [String: String] {
    let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
    return Dictionary(uniqueKeysWithValues: try names.map { ($0, try String(contentsOf: dir.appending(path: $0), encoding: .utf8)) })
}

@Test func rulesAddUpAndKeepExtensions() {
    #expect(names(["a.jpg", "b.jpg"]) { _ in } == ["a.jpg", "b.jpg"])
    #expect(names(["IMG_1.JPG", "x.png"]) { $0.name = "Holiday"; $0.number = .after; $0.digits = 3; $0.start = 9 } == ["Holiday 009.JPG", "Holiday 010.png"])
    #expect(names(["Report copy.pdf", "copy.pdf", "notes.md"]) { $0.find = "COPY" } == ["Report.pdf", "", "notes.md"], "the space left goes too")
    #expect(names(["draft one.txt"]) { $0.find = "draft"; $0.replacement = "final"; $0.before = "A "; $0.after = " (OK)" } == ["A final one (OK).txt"])
    #expect(names(["My Photo (1).JPG"]) { $0.letters = .kebab; $0.number = .before } == ["1-my-photo-1.JPG"])
    #expect(names(["Été à Paris.txt"]) { $0.letters = .snake } == ["été_à_paris.txt"])
    #expect(names(["HELLO world.txt"]) { $0.letters = .title; $0.after = " v2" } == ["Hello World v2.txt"], "typed text keeps its case")
    #expect(names(["site.tar.gz", ".env"]) { $0.after = "-old" } == ["site-old.tar.gz", ".env-old"])
}

@Test func foldersHaveNoExtensionAndDatesComeFirst() {
    var rules = RenameRules()
    rules.after = "!"
    #expect(rules.name(for: item("/tmp/v1.2", folder: true), at: 0) == "v1.2!")
    rules.stamp = .created
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    #expect(rules.name(for: item("/tmp/a.txt", created: Date(timeIntervalSince1970: 0)), at: 0, calendar: utc) == "1970-01-01 a!.txt")
    #expect(rules.name(for: item("/tmp/a.txt"), at: 0, calendar: utc) == "a!.txt", "no date, no stamp")
}

@Test func previewFindsNamesThatCantBeUsed() throws {
    let dir = try folder(["a.txt", "b.txt", "Taken.txt"])
    defer { try? FileManager.default.removeItem(at: dir) }
    var batch = RenameBatch([item(dir.path + "/a.txt"), item(dir.path + "/b.txt")])
    batch.readFolders()
    func problems(_ change: (inout RenameRules) -> Void) -> [NameProblem?] {
        var rules = RenameRules()
        change(&rules)
        return batch.preview(rules).map(\.problem)
    }
    #expect(problems { $0.name = "same" } == [.taken, .taken])
    #expect(problems { $0.find = "a"; $0.replacement = "taken" } == [.taken, nil], "someone else's name, whatever its case")
    #expect(problems { $0.find = "a"; $0.replacement = "b" } == [.taken, nil], "b.txt keeps its name")
    #expect(problems { $0.before = "x/" } == [.slash, .slash])
    #expect(problems { $0.after = ":" } == [.colon, .colon])
    #expect(problems { $0.after = String(repeating: "é", count: 130) } == [.tooLong, .tooLong])
    #expect(problems { $0.letters = .upper } == [nil, nil], "a change of case only")
}

@Test func renamingShiftsAndSwapsNamesAndUndoes() throws {
    let dir = try folder(["1.txt", "2.txt", "3.txt", "a.txt", "b.txt", "c.txt", "Case.txt"])
    defer { try? FileManager.default.removeItem(at: dir) }
    let before = try contents(dir)
    let pairs = [("1", "2"), ("2", "3"), ("3", "4"), ("a", "b"), ("b", "c"), ("c", "a"), ("Case", "case")]
    let lines = pairs.map { RenameBatch.Line(url: dir.appending(path: $0.0 + ".txt"), new: $0.1 + ".txt", problem: nil) }
    let done = RenameBatch.rename(lines)
    #expect(done.failures.isEmpty)
    #expect(try contents(dir) == Dictionary(uniqueKeysWithValues: pairs.map { ($0.1 + ".txt", $0.0 + ".txt") }))
    var errors = 0
    let redo = FileChange.moved(done.moves).undo(trash: .missing) { _ in errors += 1 }
    #expect(try contents(dir) == before && errors == 0)
    _ = redo.undo(trash: .missing) { _ in errors += 1 }
    #expect(try contents(dir)["a.txt"] == "c.txt" && errors == 0)
}

@Test func renamingNeverReplacesAnItem() throws {
    let dir = try folder(["a.txt", "b.txt", "late.txt"])
    defer { try? FileManager.default.removeItem(at: dir) }
    // "late.txt" appeared after the preview.
    let done = RenameBatch.rename([
        .init(url: dir.appending(path: "a.txt"), new: "late.txt", problem: nil),
        .init(url: dir.appending(path: "b.txt"), new: "c.txt", problem: nil),
    ])
    #expect(done.failures.map(\.url.lastPathComponent) == ["a.txt"])
    #expect(try contents(dir) == ["a.txt": "a.txt", "c.txt": "b.txt", "late.txt": "late.txt"])
}

@Test func aFolderAndWhatsInsideAreBothRenamed() throws {
    let dir = try folder([])
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir.appending(path: "old/old"), withIntermediateDirectories: true)
    let done = RenameBatch.rename([
        .init(url: dir.appending(path: "old"), new: "new", problem: nil),
        .init(url: dir.appending(path: "old/old"), new: "new", problem: nil),
    ])
    #expect(done.failures.isEmpty && FileManager.default.fileExists(atPath: dir.path + "/new/new"))
    _ = FileChange.moved(done.moves).undo(trash: .missing) { _ in }
    #expect(FileManager.default.fileExists(atPath: dir.path + "/old/old"))
}
