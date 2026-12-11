import Foundation
import Testing
@testable import KamiroKit

private func symlinkScratch() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "KamiroSymlinks-\(UUID().uuidString)").canonical
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@Test func relativeDirectorySymlinkOpensLikeFinder() throws {
    let root = try symlinkScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appending(path: "wow-data")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try Data("realm".utf8).write(to: target.appending(path: "config.wtf"))

    let link = root.appending(path: "WoW")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "wow-data")

    let listed = try FolderReader.list(root)
    let linkItem = try #require(listed.first { $0.name == "WoW" })
    #expect(linkItem.isFolder)
    #expect(linkItem.isSymbolicLink)
    #expect(!linkItem.isBrokenSymlink)
    #expect(linkItem.symlinkTarget == "wow-data")
    #expect(linkItem.size == nil)

    let inside = try FolderReader.list(linkItem.url)
    #expect(inside.map(\.name) == ["config.wtf"])
    #expect(inside.first?.url == linkItem.url.appending(path: "config.wtf").canonical)
}

@Test func parentRelativeAndAbsoluteDirectorySymlinksResolveAgainstParent() throws {
    let root = try symlinkScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = root.appending(path: "real-dir")
    let sub = root.appending(path: "nested/sub")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data("inside".utf8).write(to: target.appending(path: "hello.txt"))

    let parentRel = sub.appending(path: "up-link")
    try FileManager.default.createSymbolicLink(atPath: parentRel.path, withDestinationPath: "../../real-dir")

    let absLink = root.appending(path: "abs-link")
    try FileManager.default.createSymbolicLink(atPath: absLink.path, withDestinationPath: target.path)

    let trailingSlash = root.appending(path: "slash-link")
    try FileManager.default.createSymbolicLink(atPath: trailingSlash.path, withDestinationPath: "real-dir/")

    let chained = root.appending(path: "chained-link")
    try FileManager.default.createSymbolicLink(atPath: chained.path, withDestinationPath: "abs-link")

    for link in [parentRel, absLink, trailingSlash, chained] {
        let item = try #require(FolderReader.item(at: link))
        #expect(item.isFolder, "\(link.lastPathComponent) should be a folder")
        #expect(item.isSymbolicLink)
        #expect(!item.isBrokenSymlink)
        let children = try FolderReader.list(link)
        #expect(children.map(\.name) == ["hello.txt"], "\(link.lastPathComponent) should list target contents")
        #expect(children.first?.url == link.appending(path: "hello.txt").canonical)
    }
}

@Test func fileAndPackageSymlinksResolveCleanly() throws {
    let root = try symlinkScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let sub = root.appending(path: "sub")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    let file = root.appending(path: "notes.txt")
    try Data("hello world".utf8).write(to: file)
    let app = root.appending(path: "Tool.app")
    try FileManager.default.createDirectory(at: app.appending(path: "Contents"), withIntermediateDirectories: true)

    let relFile = root.appending(path: "link.txt")
    try FileManager.default.createSymbolicLink(atPath: relFile.path, withDestinationPath: "notes.txt")

    let parentRelFile = sub.appending(path: "up.txt")
    try FileManager.default.createSymbolicLink(atPath: parentRelFile.path, withDestinationPath: "../notes.txt")

    let absFile = root.appending(path: "abs.txt")
    try FileManager.default.createSymbolicLink(atPath: absFile.path, withDestinationPath: file.path)

    let appLink = root.appending(path: "ToolLink")
    try FileManager.default.createSymbolicLink(atPath: appLink.path, withDestinationPath: "Tool.app")

    for link in [relFile, parentRelFile, absFile] {
        let item = try #require(FolderReader.item(at: link))
        #expect(!item.isFolder)
        #expect(!item.isPackage)
        #expect(item.isSymbolicLink)
        #expect(!item.isBrokenSymlink)
        if case .target(let resolved, _) = Symlink.resolve(link) {
            #expect(resolved.resolvingSymlinksInPath().canonical == file.resolvingSymlinksInPath().canonical)
        } else {
            Issue.record("Expected \(link.lastPathComponent) to resolve to \(file.path)")
        }
    }

    let appItem = try #require(FolderReader.item(at: appLink))
    #expect(!appItem.isFolder)
    #expect(appItem.isPackage)
    #expect(appItem.isSymbolicLink)
    #expect(!appItem.isBrokenSymlink)

    // Opening a package symlink selects it in its parent instead of browsing into Contents.
    let request = try #require(OpenRequest(appLink))
    #expect(request.folder == root)
    #expect(request.select == appLink)
}

@Test func brokenSymlinksAreReportedAndNeverCrash() throws {
    let root = try symlinkScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "plain.txt")
    try Data("x".utf8).write(to: file)

    let broken = root.appending(path: "dangling")
    try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "missing-folder")

    let brokenParent = root.appending(path: "dangling-up")
    try FileManager.default.createSymbolicLink(atPath: brokenParent.path, withDestinationPath: "../nope")

    let brokenChain = root.appending(path: "chain-broken")
    try FileManager.default.createSymbolicLink(atPath: brokenChain.path, withDestinationPath: "dangling")

    let fileWithSlash = root.appending(path: "not-a-dir")
    try FileManager.default.createSymbolicLink(atPath: fileWithSlash.path, withDestinationPath: "plain.txt/")

    let kinds = KindCache()
    for (link, expectedRaw) in [
        (broken, "missing-folder"),
        (brokenParent, "../nope"),
        (brokenChain, "dangling"),
        (fileWithSlash, "plain.txt/"),
    ] {
        #expect(Symlink.resolve(link) == .broken(rawTarget: expectedRaw))
        let item = try #require(FolderReader.item(at: link))
        #expect(!item.isFolder)
        #expect(item.isSymbolicLink)
        #expect(item.isBrokenSymlink)
        #expect(item.symlinkTarget == expectedRaw)
        #expect(kinds.kind(of: item) == KindCache.symbolicLink)
        #expect(throws: FolderError.brokenSymlink(target: expectedRaw)) {
            try FolderReader.list(link)
        }
    }
}

@Test func symlinkLoopsAreDetectedWithoutHanging() throws {
    let root = try symlinkScratch()
    defer { try? FileManager.default.removeItem(at: root) }

    let selfLoop = root.appending(path: "self")
    try FileManager.default.createSymbolicLink(atPath: selfLoop.path, withDestinationPath: "self")

    let loopA = root.appending(path: "loopA")
    let loopB = root.appending(path: "loopB")
    try FileManager.default.createSymbolicLink(atPath: loopA.path, withDestinationPath: "loopB")
    try FileManager.default.createSymbolicLink(atPath: loopB.path, withDestinationPath: "loopA")

    for (link, raw) in [(selfLoop, "self"), (loopA, "loopB"), (loopB, "loopA")] {
        #expect(Symlink.resolve(link) == .loop(rawTarget: raw))
        let item = try #require(FolderReader.item(at: link))
        #expect(!item.isFolder)
        #expect(item.isSymbolicLink)
        #expect(item.isBrokenSymlink)
        #expect(throws: FolderError.symlinkLoop) {
            try FolderReader.list(link)
        }
    }
}

@Test func folderSizeAndDiskUsageDoNotFollowSymlinksOrLoop() throws {
    let root = try symlinkScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let dataDir = root.appending(path: "wow-data")
    try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
    let big = dataDir.appending(path: "archive.bin")
    try Data(repeating: 42, count: 120_000).write(to: big)

    let baseline = try FolderSize.measure(root)
    let diskBaseline = try DiskUsage.scan(root).size

    // Add a relative directory symlink, a file symlink, a broken symlink, and an ancestor cycle.
    try FileManager.default.createSymbolicLink(atPath: root.appending(path: "WoW").path, withDestinationPath: "wow-data")
    try FileManager.default.createSymbolicLink(atPath: root.appending(path: "archive-link.bin").path, withDestinationPath: "wow-data/archive.bin")
    try FileManager.default.createSymbolicLink(atPath: root.appending(path: "broken").path, withDestinationPath: "does-not-exist")
    try FileManager.default.createSymbolicLink(atPath: dataDir.appending(path: "cycle").path, withDestinationPath: "..")

    // Symlinks must not be followed (no double-counting, no infinite loop).
    #expect(try FolderSize.measure(root) == baseline)
    #expect(try DiskUsage.scan(root).size == diskBaseline)
    // Scanning a directory symlink as the root still works without following inner symlinks.
    #expect(try DiskUsage.scan(root.appending(path: "WoW")).size == diskBaseline)
}
