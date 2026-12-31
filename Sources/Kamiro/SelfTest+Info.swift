import AppKit
import AppTestKit
import ImageIO
import KamiroKit
import UniformTypeIdentifiers

/// Photo and song info: shown (S-071), edited (S-072, S-073) and found online (S-074).
extension SelfTest {
    /// Two photos ten minutes apart, one with a place, and a FLAC with a cover, in "Info" in the sample tree.
    static func makeInfoSamples(in seed: URL) async -> URL {
        let folder = seed.appending(path: "Info").canonical
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let owl = CGImageSourceCreateWithURL(seed.appending(path: "Owl.jpg") as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        for (name, time) in [("Beach.jpg", "2026:07:14 15:20:00"), ("Harbor.jpg", "2026:07:14 15:30:00")] {
            guard let owl, let out = CGImageDestinationCreateWithURL(folder.appending(path: name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            var details: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: time],
                                            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 17"]]
            if name == "Beach.jpg" {
                details[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 45.5017, kCGImagePropertyGPSLatitudeRef: "N",
                                                          kCGImagePropertyGPSLongitude: 73.5673, kCGImagePropertyGPSLongitudeRef: "W"] as [CFString: Any]
            }
            CGImageDestinationAddImage(out, owl, details as CFDictionary)
            CGImageDestinationFinalize(out)
        }
        try? FileManager.default.removeItem(at: folder.appending(path: "Night Drive.flac"))
        let tone = folder.appending(path: "Night Drive.wav")
        writeTone(to: tone)
        if let song = try? await Converter.convert(tone, to: .flac) {
            let edit = SongEdit(title: "Night Drive", artist: "The Owls", album: "Nocturnes",
                                cover: CoverPicture.read(seed.appending(path: "Owl.jpg")).map { .set($0) })
            _ = try? await edit.save(to: song, trash: FileUndo.trash)
        }
        try? FileManager.default.removeItem(at: tone)
        return folder
    }

    /// Find Info Online…, with the sample matches: test runs never go online.
    private static func findOnline(browser: BrowserModel, song: URL, opened: () async -> InfoSession?, settled: () async -> Void) async {
        check("finding song info online is off until it's turned on", !SongFinder.isOn && SongFinder.source is SampleSongs)
        browser.selection = [song]
        let before = await SongInfo.read(song)
        guard let session = await opened() else {
            check("the song opens the sheet again", false)
            return
        }
        check("nothing is looked up until the button is clicked", session.finder.state == .idle && session.finder.matches.isEmpty)
        session.findOnline()
        await session.settleFinding()
        check("the matches are listed, and nothing is filled yet", session.finder.matches.count == 2 && (session.finder.matches.first?.duration ?? 0) > 0 && !session.canSave)
        session.pick("1")
        check("Save waits for the cover", session.isGettingCover && !session.canSave)
        await session.settleFinding()
        check("a match fills the title and brings its cover", session.title == "Night Drive" && session.shownCover != nil && session.canSave)
        session.pick("2")
        await session.settleFinding()
        check("a match with no cover says so and leaves the song's own", session.album == "Live in Montréal" && session.shownCover == nil && session.coverNote != nil)
        check("the file is untouched until Save", await SongInfo.read(song) == before)
        session.pick("1")
        await session.settleFinding()
        browser.saveInfo(session)
        await settled()
        let after = await SongInfo.read(song)
        check("Save writes what was found, with the cover", after?.title == "Night Drive" && after?.album == "Nocturnes" && after?.cover != nil)
        FileUndo.manager.undo()
        await settled()
        check("Undo brings the song back as it was", await SongInfo.read(song) == before)
        browser.refresh()
        await browser.waitUntilLoaded()
        browser.selection = [song]
        if let failing = await opened() {
            failing.title = "Offline"
            failing.findOnline()
            await failing.settleFinding()
            check("no connection says so", failing.finder.state == .failed(.offline))
            failing.artist = "Nobody"
            failing.title = "Nothing"
            failing.findOnline()
            await failing.settleFinding()
            check("no match says what was looked for", failing.finder.state == .done && failing.finder.matches.isEmpty && failing.finder.title == "Nothing")
        }
        browser.editingInfo = nil
        try? await Task.sleep(for: .seconds(0.5))
    }

    static func info(browser: BrowserModel, seed: URL) async {
        let folder = await makeInfoSamples(in: seed)
        func url(_ name: String) -> URL { folder.appending(path: name).canonical }
        func settled() async {
            await FileUndo.settle()
            await browser.waitUntilLoaded()
        }
        func opened() async -> InfoSession? {
            browser.beginEditingInfo()
            await browser.editingInfo?.read()
            return browser.editingInfo
        }
        try? await Task.sleep(for: .seconds(0.8))
        browser.go(to: folder)
        await browser.waitUntilLoaded()

        let photo = InspectorFacts.details(await ItemFacts.media(of: url("Beach.jpg")))
        check("a photo shows its date, camera and place", photo.map(\.label) == [String(localized: "Date Taken"), String(localized: "Camera"), String(localized: "Location")]
              && photo.contains { $0.value == "Apple iPhone 17" }, "\(photo.map(\.value))")
        let song = InspectorFacts.details(await ItemFacts.media(of: url("Night Drive.flac")))
        check("a song shows its title, artist and album", song.map(\.value) == ["Night Drive", "The Owls", "Nocturnes"], "\(song.map(\.value))")

        let photos = [url("Beach.jpg"), url("Harbor.jpg")]
        browser.selection = Set(photos)
        let title = String(localized: "Edit Info of \(2) Photos") + "…"
        check("two photos get Edit Info of 2 Photos…", browser.contextMenu(onItems: true).items.contains { $0.title == title }, browser.infoTitle ?? "none")
        browser.selection = [url("Beach.jpg"), url("Night Drive.flac")]
        check("a photo and a song together can't be edited", browser.infoTitle == nil)

        browser.selection = Set(photos)
        guard let session = await opened(), let date = session.date else {
            check("Edit Info opens the sheet", false)
            return
        }
        for _ in 0..<40 where browser.details?.table?.window?.attachedSheet == nil { try? await Task.sleep(for: .milliseconds(50)) }
        check("Edit Info opens the sheet, with nothing to save yet", browser.details?.table?.window?.attachedSheet != nil && !session.canSave && session.placed == 1)
        session.date = date.addingTimeInterval(-3600)
        session.removesPlace = true
        browser.saveInfo(session)
        await settled()
        let after = photos.map(PhotoInfo.read)
        check("both photos move by an hour and lose their place", after.map { $0?.date } == [date.addingTimeInterval(-3600), date.addingTimeInterval(-3000)]
              && after.allSatisfy { $0?.hasPlace == false } && browser.selection == Set(photos), "\(after)")
        FileUndo.manager.undo()
        await settled()
        check("one Undo brings both originals back", PhotoInfo.read(photos[0])?.date == date && PhotoInfo.read(photos[0])?.hasPlace == true
              && PhotoInfo.read(photos[1])?.date == date.addingTimeInterval(600))
        browser.refresh()
        await browser.waitUntilLoaded()

        browser.selection = [url("Night Drive.flac")]
        guard let edit = await opened() else {
            check("a song opens the sheet", false)
            return
        }
        check("a song's sheet has its values and cover", edit.title == "Night Drive" && edit.artist == "The Owls" && edit.shownCover != nil)
        edit.title = "Chanson d’été"
        edit.removeCover()
        browser.saveInfo(edit)
        await settled()
        check("the song has its new title and no cover, and keeps the rest",
              await SongInfo.read(url("Night Drive.flac")) == SongInfo(title: "Chanson d’été", artist: "The Owls", album: "Nocturnes"))

        // A locked file is left alone, and the alert says so.
        browser.selection = [photos[1]]
        try? ItemFlags.setLocked(true, photos[1])
        if let locked = await opened() {
            locked.date = date
            browser.saveInfo(locked)
        }
        await settled()
        check("a locked photo isn't changed, and says why", browser.infoFailure?.count == 1 && PhotoInfo.read(photos[1])?.date == date.addingTimeInterval(600),
              browser.infoFailure?.message ?? "no message")
        browser.infoFailure = nil
        try? ItemFlags.setLocked(false, photos[1])
        await findOnline(browser: browser, song: url("Night Drive.flac"), opened: opened, settled: settled)
        try? await Task.sleep(for: .seconds(0.5))
        browser.go(to: seed)
        await browser.waitUntilLoaded()
        try? FileManager.default.removeItem(at: folder)
    }
}
