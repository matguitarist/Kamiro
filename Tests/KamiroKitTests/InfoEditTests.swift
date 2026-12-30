import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import KamiroKit

private struct Box {
    let folder: URL
    let trash: TrashCan

    init() throws {
        folder = URL(filePath: NSTemporaryDirectory()).appending(path: "kamiro-info-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        trash = .folder(folder.appending(path: "trash"))
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private func pixels(_ url: URL) -> Data? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.dataProvider?.data as Data?
}

private let taken = PhotoInfo.format.date(from: "2024:01:02 03:04:05")!

// MARK: S-071, S-072 Photos

@Test func photosTellTheirDateCameraAndPlace() throws {
    let box = try Box()
    defer { box.remove() }
    let info = try #require(PhotoInfo.read(try photo("photo.jpg", in: box.folder)))
    #expect(info == PhotoInfo(date: taken, camera: "TestCam", latitude: 45.5, longitude: -73.5))
}

@Test func photoInfoChangesWithoutTouchingThePicture() async throws {
    let box = try Box()
    defer { box.remove() }
    let jpeg = try photo("photo.jpg", in: box.folder)
    var photos = [jpeg]
    for format in [Conversion.heic, .tiff] where format.isAvailable { photos.append(try await Converter.convert(jpeg, to: format)) }
    let edit = PhotoEdit(dates: .init(shift: 3600, missing: .distantPast), removesPlace: true)
    for url in photos {
        let before = pixels(url), created = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: url.path)
        try Tags.set("Trip", present: true, on: [url])
        let change = try await edit.save(to: url, trash: box.trash)
        let after = PhotoInfo.read(url)
        #expect(after == PhotoInfo(date: taken.addingTimeInterval(3600), camera: "TestCam"), "\(url.lastPathComponent)")
        #expect(pixels(url) == before && before != nil, "\(url.lastPathComponent)")
        #expect(PhotoDetails(url).city == nil && PhotoDetails(url).profile == "Display P3", "\(url.lastPathComponent)")
        #expect(ItemFacts.tags(of: url) == ["Trip"], "\(url.lastPathComponent)")
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date == created)
        // One Undo brings the original back.
        _ = change.undo(trash: box.trash) { Issue.record($0) }
        #expect(PhotoInfo.read(url)?.date == taken && PhotoInfo.read(url)?.hasPlace == true, "\(url.lastPathComponent)")
    }
}

@Test func photosKeepTheTimeBetweenThem() {
    let edit = PhotoEdit(dates: .init(shift: -86400, missing: taken))
    #expect(edit.date(for: PhotoInfo(date: taken.addingTimeInterval(50))) == taken.addingTimeInterval(50 - 86400))
    #expect(edit.date(for: PhotoInfo()) == taken)
    #expect(PhotoEdit(removesPlace: true).date(for: PhotoInfo()) == nil)
}

@Test func onlyFilesThatCanBeEditedWholeAreOffered() {
    func url(_ name: String) -> URL { URL(filePath: "/p/\(name)") }
    #expect(InfoKind.shared(by: [url("a.JPG"), url("b.heic")]) == .photo)
    #expect(InfoKind.shared(by: [url("a.mp3"), url("b.flac"), url("c.m4a")]) == .song)
    #expect(InfoKind.shared(by: [url("a.jpg"), url("b.mp3")]) == nil && InfoKind.shared(by: []) == nil)
    #expect(InfoKind(url("a.png")) == nil && InfoKind(url("a.wav")) == nil)
}

@Test func aLockedFileOrADiskWithNoTrash() async throws {
    let box = try Box()
    defer { box.remove() }
    let url = try photo("photo.jpg", in: box.folder)
    let edit = PhotoEdit(removesPlace: true)
    try ItemFlags.setLocked(true, url)
    await #expect(throws: InfoError.locked) { try await edit.save(to: url, trash: box.trash) }
    try ItemFlags.setLocked(false, url)
    #expect(PhotoInfo.read(url)?.hasPlace == true)
    let change = try await edit.save(to: url, trash: .missing)
    #expect(change.isEmpty && PhotoInfo.read(url)?.hasPlace == false)
    #expect(try FileManager.default.contentsOfDirectory(atPath: box.folder.path) == ["photo.jpg"])
}

// MARK: S-073 Songs

private let ffmpeg = URL(filePath: "/opt/homebrew/bin/ffmpeg")
private let hasFFmpeg = FileManager.default.isExecutableFile(atPath: ffmpeg.path)

/// Stands for the sound: an MPEG frame header, then bytes with FF 00 pairs that must not change.
private let sound = Data([0xFF, 0xFB, 0x90, 0x00] + (0..<2000).map { $0 % 7 == 0 ? 0xFF : UInt8($0 % 3) })

private func sizeBytes(_ size: Int, version: UInt8) -> [UInt8] {
    switch version {
    case 2: [16, 8, 0].map { UInt8(size >> $0 & 0xFF) }
    case 3: [24, 16, 8, 0].map { UInt8(size >> $0 & 0xFF) }
    default: [21, 14, 7, 0].map { UInt8(size >> $0 & 0x7F) }
    }
}

private func mp3(_ version: UInt8, _ frames: [(String, [UInt8])], old: Bool = false, plainSizes: Bool = false) -> Data {
    var body: [UInt8] = []
    for (id, content) in frames {
        body += Array(id.utf8) + sizeBytes(content.count, version: plainSizes ? 3 : version) + (version == 2 ? [] : [0, 0]) + content
    }
    body += [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    var file = Data(Array("ID3".utf8) + [version, 0, 0] + sizeBytes(body.count, version: 4) + body) + sound
    if old { file += Data("TAG".utf8) + Data("Old Title".utf8) + Data(count: 21) + Data(count: 95) }
    return file
}

private let red = Data([0xFF, 0xD8, 0xFF, 0x00, 0x11, 0x22]), blue = Data([0x89, 0x50, 0x4E, 0x47, 0xFF, 0x00, 0x33])

@Test(arguments: [UInt8(2), 3, 4]) func mp3TagsChangeInTheirOwnVersion(_ version: UInt8) async throws {
    let box = try Box()
    defer { box.remove() }
    let url = box.folder.appending(path: "song.mp3")
    let title = version == 2 ? "TT2" : "TIT2", artist = version == 2 ? "TP1" : "TPE1", comment = version == 2 ? "COM" : "COMM"
    let picture: (String, [UInt8]) = version == 2 ? ("PIC", [0] + Array("JPG".utf8) + [3, 0] + red)
        : ("APIC", [1] + Array("image/jpeg".utf8) + [0, 3, 0xFF, 0xFE, 0x41, 0, 0, 0] + red)
    let note = [UInt8(0)] + Array("eng".utf8) + [0] + Array("Keep me".utf8)
    try mp3(version, [(title, [0] + Array("Old".utf8)), (artist, [1, 0xFF, 0xFE, 0xE9, 0]), (comment, note), picture], old: true).write(to: url)
    #expect(await SongInfo.read(url) == SongInfo(title: "Old", artist: "é", cover: red))
    let change = try await SongEdit(title: "Été 日本", album: "New", cover: .set(blue)).save(to: url, trash: box.trash)
    #expect(await SongInfo.read(url) == SongInfo(title: "Été 日本", artist: "é", album: "New", cover: blue))
    let file = try Data(contentsOf: url)
    let tag = try ID3Tag(file: file)
    #expect(tag.version == version && tag.frames.first { $0.id == comment }?.body == note)
    #expect(file.range(of: sound) != nil && file.suffix(128).starts(with: Array("TAG".utf8)) && file.range(of: Data("Old Title".utf8)) == nil)
    _ = change.undo(trash: box.trash) { Issue.record($0) }
    #expect(await SongInfo.read(url)?.title == "Old")
    _ = try await SongEdit(title: "", cover: .remove).save(to: url, trash: box.trash)
    #expect(await SongInfo.read(url) == SongInfo(artist: "é"))
}

@Test func mp3sFromOldiTunesAndWithoutATag() async throws {
    let box = try Box()
    defer { box.remove() }
    // 2.4 with plain sizes: a frame over 127 bytes reads differently both ways.
    let long = String(repeating: "a", count: 300)
    let old = try ID3Tag(file: mp3(4, [("TIT2", [3] + Array(long.utf8)), ("TPE1", [3] + Array("Me".utf8))], plainSizes: true))
    #expect(old.info == SongInfo(title: long, artist: "Me"))
    let bare = box.folder.appending(path: "bare.mp3")
    try sound.write(to: bare)
    _ = try await SongEdit(artist: "Someone").save(to: bare, trash: box.trash)
    #expect(await SongInfo.read(bare) == SongInfo(artist: "Someone"))
    #expect(try Data(contentsOf: bare).suffix(sound.count) == sound)
    // A damaged tag is refused, and the file stays as it was.
    var damaged = mp3(3, [("TIT2", [0, 65])])
    damaged[14] = 0x7F
    let url = box.folder.appending(path: "damaged.mp3")
    try damaged.write(to: url)
    await #expect(throws: InfoError.unreadable) { try await SongEdit(title: "x").save(to: url, trash: box.trash) }
    #expect(try Data(contentsOf: url) == damaged)
}

@Test(.enabled(if: hasFFmpeg), arguments: ["mp3", "flac", "m4a"]) func realSongsKeepTheirSoundAndOtherTags(_ ext: String) async throws {
    let box = try Box()
    defer { box.remove() }
    let url = box.folder.appending(path: "song.\(ext)"), sum = box.folder.appending(path: "sum")
    func run(_ arguments: [String]) async throws {
        try await ToolRun.run(ffmpeg, ["-nostdin", "-y", "-v", "error"] + arguments, cancel: CancelFlag())
    }
    func soundSum() async throws -> String {
        try await run(["-i", url.path, "-map", "0:a", "-c", "copy", "-f", "md5", sum.path])
        return try String(contentsOf: sum, encoding: .utf8)
    }
    try await run(["-f", "lavfi", "-i", "sine=440:d=2", "-metadata", "title=Old", "-metadata", "artist=Me", "-metadata", "genre=Rock",
                   "-metadata", "track=3/9", url.path])
    let before = try await soundSum()
    let cover = try Data(contentsOf: photo("cover.jpg", in: box.folder))
    _ = try await SongEdit(title: "Été", album: "Disque", cover: .set(cover)).save(to: url, trash: box.trash)
    #expect(await SongInfo.read(url) == SongInfo(title: "Été", artist: "Me", album: "Disque", cover: cover))
    #expect(try await soundSum() == before)
    // FFmpeg reads the same tags, the ones left alone too.
    let list = box.folder.appending(path: "tags.txt")
    try await run(["-i", url.path, "-f", "ffmetadata", list.path])
    let tags = try String(contentsOf: list, encoding: .utf8).lowercased()
    for line in ["title=été", "artist=me", "album=disque", "genre=rock", "track=3"] { #expect(tags.contains(line), "\(ext) \(line)\n\(tags)") }
    _ = try await SongEdit(cover: .remove).save(to: url, trash: box.trash)
    #expect(await SongInfo.read(url)?.cover == nil)
}
