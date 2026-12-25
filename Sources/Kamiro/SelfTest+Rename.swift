import AppKit
import AppTestKit
import KamiroKit

/// Renaming several items with the sheet (S-064).
extension SelfTest {
    static func renameItems(browser: BrowserModel, seed: URL) async {
        let files = FileManager.default
        let folder = seed.appending(path: "Batch")
        func names() -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
        func settled() async {
            await FileUndo.settle()
            await browser.waitUntilLoaded()
        }
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["IMG_1.JPG", "IMG_2.JPG", "IMG_10.JPG", "Trip 2.JPG"] { try? Data(name.utf8).write(to: folder.appending(path: name)) }
        // The folder watcher reports these first, so its reload doesn't land during the checks.
        try? await Task.sleep(for: .seconds(0.8))
        browser.go(to: folder)
        await browser.waitUntilLoaded()

        let stripes = browser.details?.table?.subviews.filter { !($0 is NSTableRowView) } ?? []
        check("the empty rows below a short folder are drawn again when it opens",
              !stripes.isEmpty && stripes.allSatisfy { $0.layerContentsRedrawPolicy == .duringViewResize }, "\(stripes.count)")

        browser.selection = [folder.appending(path: "IMG_1.JPG").canonical]
        check("one item renames in place", browser.renameTitle == String(localized: "Rename"))
        browser.selection = Set(["IMG_1.JPG", "IMG_2.JPG", "IMG_10.JPG"].map { folder.appending(path: $0).canonical })
        let title = String(localized: "Rename \(3) Items…")
        check("several items get Rename 3 Items…, in the File menu and the right-click menu",
              browser.contextMenu(onItems: true).items.contains { $0.title == title } && browser.renameTitle == title)
        _ = browser.handleReturn()
        guard let session = browser.renaming else {
            check("Return opens the Rename Items sheet", false)
            return
        }
        for _ in 0..<40 where !session.isReady || browser.details?.table?.window?.attachedSheet == nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
        check("Return opens the Rename Items sheet", session.isReady && browser.details?.table?.window?.attachedSheet != nil
              && !session.canRename)
        // Typed, not set: the first field must have the keyboard.
        let editor = browser.details?.table?.window?.attachedSheet?.firstResponder as? NSTextView
        editor?.insertText("Trip", replacementRange: NSRange(location: NSNotFound, length: 0))
        try? await Task.sleep(for: .milliseconds(200))
        check("typing goes to New Name at once", session.rules.name == "Trip", session.rules.name)
        session.rules.name = "Trip"
        check("one new name for all gets a number, in the list's order", session.rules.number == .after
              && session.lines.map(\.new) == ["Trip 1.JPG", "Trip 2.JPG", "Trip 3.JPG"], "\(session.lines.map(\.new))")
        check("a name already in the folder stops the rename", session.firstProblem?.new == "Trip 2.JPG" && !session.canRename)
        session.rules.start = 5
        session.rules.digits = 2
        check("the preview follows the rules", session.canRename && session.lines.last?.new == "Trip 07.JPG")
        browser.rename(session)
        await settled()
        check("Rename gives every item its new name, selected", names() == ["Trip 05.JPG", "Trip 06.JPG", "Trip 07.JPG", "Trip 2.JPG"]
              && browser.selection.count == 3 && browser.renaming == nil, "\(names()) \(browser.selection.count)")
        FileUndo.manager.undo()
        await settled()
        check("one Undo puts every name back", names() == ["IMG_1.JPG", "IMG_10.JPG", "IMG_2.JPG", "Trip 2.JPG"], "\(names())")
        // Undo leaves the list to the folder watcher.
        browser.refresh()
        await browser.waitUntilLoaded()

        browser.selection = Set(["IMG_1.JPG", "IMG_2.JPG"].map { folder.appending(path: $0).canonical })
        browser.beginRename()
        await browser.renaming?.readFolders()
        browser.renaming?.rules.find = "IMG_"
        browser.renaming?.rules.replacement = "New "
        // A name taken after the preview was made.
        try? Data("late".utf8).write(to: folder.appending(path: "New 2.JPG"))
        if let session = browser.renaming { browser.rename(session) }
        await settled()
        check("an item whose name was taken meanwhile keeps its own, and says so",
              names() == ["IMG_10.JPG", "IMG_2.JPG", "New 1.JPG", "New 2.JPG", "Trip 2.JPG"] && browser.renameFailure?.count == 1,
              "\(names()) \(browser.renameFailure?.message ?? "no message")")
        browser.renameFailure = nil
        try? await Task.sleep(for: .seconds(0.5))
        browser.go(to: seed)
        await browser.waitUntilLoaded()
        try? files.removeItem(at: folder)
    }
}
