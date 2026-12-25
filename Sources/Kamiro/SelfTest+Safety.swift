import AppKit
import AppTestKit
import KamiroKit

/// Files stay whole when a disk has no Trash, when Kamiro quits during a transfer, and when the
/// window that started it closes.
extension SelfTest {
    static func safety(browser: BrowserModel, seed: URL) async {
        let files = FileManager.default
        let center = TransferCenter.shared
        let from = seed.appending(path: "Safety/from"), to = seed.appending(path: "Safety/to")
        func names() -> [String] { ((try? files.contentsOfDirectory(atPath: to.path)) ?? []).sorted() }
        func text() -> String? { try? String(contentsOf: to.appending(path: "a.txt"), encoding: .utf8) }
        for (folder, content) in [(from, "new"), (to, "old")] {
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data(content.utf8).write(to: folder.appending(path: "a.txt"))
        }
        try? Data("x".utf8).write(to: to.appending(path: "gone.txt"))
        // The folder watcher reports these first, so its reload doesn't land during the checks.
        try? await Task.sleep(for: .seconds(0.8))
        browser.go(to: to)
        await browser.waitUntilLoaded()

        browser.selection = [to.appending(path: "gone.txt")]
        browser.trashSelection()
        check("trashing runs in the background, and Undo is there at once",
              FileUndo.isBusy && FileUndo.manager.undoActionName == String(localized: "Move to Trash"))
        FileUndo.manager.undo()
        await FileUndo.settle()
        check("…and puts the item back, even asked before the end", names() == ["a.txt", "gone.txt"] && !FileUndo.isBusy, "\(names())")
        FileUndo.manager.redo()
        await FileUndo.settle()
        check("…with a Redo", names() == ["a.txt"], "\(names())")
        FileUndo.manager.undo()
        await FileUndo.settle()
        browser.refresh()
        await browser.waitUntilLoaded()

        FileUndo.manager.removeAllActions()
        FileUndo.testTrash = .missing
        browser.selection = [to.appending(path: "gone.txt")]
        browser.trashSelection()
        await FileUndo.settle()
        await browser.waitUntilLoaded()
        check("Move to Trash on a disk without one asks to delete instead",
              browser.pendingDelete == [to.appending(path: "gone.txt")] && browser.deleteHasNoTrash && names().contains("gone.txt"))
        check("…with nothing to undo", !FileUndo.manager.canUndo)
        try? await Task.sleep(for: .seconds(0.5))
        browser.deleteImmediately()
        await FileUndo.settle()
        try? await Task.sleep(for: .seconds(0.5))
        check("…and deletes once confirmed", names() == ["a.txt"], "\(names())")
        FileUndo.testTrash = nil

        /// A copy that waits for the answer to a name conflict.
        func startCopy() async {
            center.start(.copy, sources: [from.appending(path: "a.txt")], into: to, browser: browser)
            for _ in 0..<40 where browser.conflicts.isEmpty { try? await Task.sleep(for: .seconds(0.05)) }
            try? await Task.sleep(for: .seconds(0.3))
        }
        let terminate = center.terminate
        var quits = 0
        center.terminate = { quits += 1 }
        await startCopy()
        check("a copy waiting for an answer counts as running", !center.isIdle && browser.conflicts.count == 1)
        check("Quit When Finished keeps Kamiro open", center.quit(.finish) == .terminateCancel && quits == 0 && !center.isIdle)
        browser.conflicts.first?.answer(ConflictAnswer(.skip))
        await center.waitUntilIdle()
        check("…and quits after the last transfer", quits == 1, "\(quits)")

        await startCopy()
        check("Cancel keeps the transfer going", center.quit(.cancel) == .terminateCancel && !center.quitsWhenIdle && !center.isIdle)
        check("Stop and Quit waits for the transfer to clean up", center.quit(.stop) == .terminateCancel && quits == 1)
        await center.waitUntilIdle()
        check("…then quits, with the old file untouched", quits == 2 && names() == ["a.txt"] && text() == "old", "\(quits) \(names())")

        browser.selection = [to.appending(path: "a.txt")]
        browser.trashSelection()
        let reply = NSApp.delegate?.applicationShouldTerminate?(NSApp)
        check("quitting waits for a Move to Trash still going", reply == .terminateCancel && quits == 2 && FileUndo.isBusy, "\(quits)")
        await FileUndo.settle()
        try? await Task.sleep(for: .seconds(0.2))
        check("…then quits", quits == 3 && names().isEmpty, "\(quits) \(names())")
        FileUndo.manager.undo()
        await FileUndo.settle()
        try? await Task.sleep(for: .seconds(0.8))
        await browser.waitUntilLoaded()
        center.terminate = terminate

        await startCopy()
        browser.windowClosed()
        for _ in 0..<40 where !center.isIdle { try? await Task.sleep(for: .seconds(0.05)) }
        check("closing the last window with a conflict open keeps both items",
              center.isIdle && names() == ["a 2.txt", "a.txt"] && text() == "old",
              "\(names()), idle \(center.isIdle), other windows \(BrowserModel.open.map { "\($0.folder.lastPathComponent) \($0.conflicts.count) \($0.details?.table?.window?.isVisible ?? false)" })")
        browser.windowOpened()

        // A folder that changes faster than it can be read, as during a download of many files.
        browser.go(to: seed.appending(path: "10k"))
        await browser.waitUntilLoaded()
        let arrival = seed.appending(path: "10k/arriving.txt")
        try? Data("x".utf8).write(to: arrival)
        var appeared = false
        for _ in 0..<200 where !appeared {
            browser.folderChanged()
            try? await Task.sleep(for: .milliseconds(10))
            appeared = browser.items.contains { $0.url == arrival.canonical }
        }
        check("a big folder shows new files while others keep arriving", appeared)
        try? files.removeItem(at: arrival)

        // A search that walks a big tree (test runs never ask Spotlight).
        browser.go(to: VirtualPlace.search(Search(text: "finder", scope: URL(filePath: "/System/Library"))).url)
        for _ in 0..<150 where !browser.isSearching { try? await Task.sleep(for: .milliseconds(100)) }
        let early = browser.items.count
        check("a long search shows what it has found so far", browser.isSearching && early > 0 && browser.state == .ready, "\(early)")
        browser.go(to: seed)
        await browser.waitUntilLoaded()
        try? await Task.sleep(for: .seconds(0.7))
        check("…and leaving it stops it", !browser.isSearching && browser.folder == seed.canonical && !browser.items.isEmpty
              && browser.items.allSatisfy { $0.url.deletingLastPathComponent().canonical == seed.canonical })
        try? files.removeItem(at: seed.appending(path: "Safety"))
    }
}
