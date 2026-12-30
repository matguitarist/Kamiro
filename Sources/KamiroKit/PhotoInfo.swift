import Foundation
import ImageIO

/// What a photo says about itself (S-071). The date is the camera's clock, kept as if it were GMT:
/// it reads the same wherever the Mac is.
public struct PhotoInfo: Equatable, Sendable {
    public var date: Date?
    public var camera: String?
    /// Degrees: north and east are positive.
    public var latitude: Double?
    public var longitude: Double?

    public init(date: Date? = nil, camera: String? = nil, latitude: Double? = nil, longitude: Double? = nil) {
        self.date = date
        self.camera = camera
        self.latitude = latitude
        self.longitude = longitude
    }

    public var hasPlace: Bool { latitude != nil && longitude != nil }

    public static let clock = TimeZone(secondsFromGMT: 0)!

    /// "2024:01:02 03:04:05", as cameras write it.
    static let format: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = clock
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return format
    }()

    public static func read(_ url: URL) -> PhotoInfo? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        return PhotoInfo(all)
    }

    init(_ properties: [CFString: Any]) {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        date = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(Self.format.date)
        let make = (tiff?[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let model = (tiff?[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        // "Canon" and "Canon EOS R5" read as one name.
        let name = model.localizedCaseInsensitiveContains(make) || make.isEmpty ? model : "\(make) \(model)"
        camera = name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name.trimmingCharacters(in: .whitespaces)
        if let north = gps?[kCGImagePropertyGPSLatitude] as? Double, let east = gps?[kCGImagePropertyGPSLongitude] as? Double {
            latitude = (gps?[kCGImagePropertyGPSLatitudeRef] as? String) == "S" ? -abs(north) : north
            longitude = (gps?[kCGImagePropertyGPSLongitudeRef] as? String) == "W" ? -abs(east) : east
        }
    }
}

/// What to change in photos (S-072).
public struct PhotoEdit: Equatable, Sendable {
    public struct Dates: Equatable, Sendable {
        /// Seconds every date moves by, so the time between photos stays.
        public var shift: TimeInterval
        /// The date for a photo that has none.
        public var missing: Date

        public init(shift: TimeInterval, missing: Date) {
            self.shift = shift
            self.missing = missing
        }
    }

    public var dates: Dates?
    public var removesPlace: Bool

    public init(dates: Dates? = nil, removesPlace: Bool = false) {
        self.dates = dates
        self.removesPlace = removesPlace
    }

    public var isEmpty: Bool { dates == nil && !removesPlace }

    func date(for info: PhotoInfo) -> Date? {
        guard let dates else { return info.date }
        return info.date.map { $0.addingTimeInterval(dates.shift) } ?? dates.missing
    }

    @concurrent
    public func save(to source: URL, trash: TrashCan) async throws -> FileChange {
        guard let before = PhotoInfo.read(source) else { throw InfoError.unreadable }
        return try await FileInfo.replace(source, trash: trash) { out in
            try write(source, before, to: out)
            // ImageIO can say yes and leave a value as it was.
            guard let after = PhotoInfo.read(out), after.date == date(for: before), after.camera == before.camera,
                  removesPlace ? !after.hasPlace : after.hasPlace == before.hasPlace,
                  Self.count(out) == Self.count(source) else { throw InfoError.notSaved }
        }
    }

    private static func count(_ url: URL) -> Int { CGImageSourceCreateWithURL(url as CFURL, nil).map(CGImageSourceGetCount) ?? 0 }

    /// Copies the compressed picture as it is, HDR and Live Photo link included, with new metadata.
    private func write(_ source: URL, _ info: PhotoInfo, to out: URL) throws {
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil), let type = CGImageSourceGetType(input),
              let output = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil) else { throw InfoError.unreadable }
        let old = CGImageSourceCopyMetadataAtIndex(input, 0, nil)
        let metadata = old.flatMap(CGImageMetadataCreateMutableCopy) ?? CGImageMetadataCreateMutable()
        if removesPlace, let old {
            for tag in CGImageMetadataCopyTags(old) as? [CGImageMetadataTag] ?? [] {
                guard let prefix = CGImageMetadataTagCopyPrefix(tag) as String?, let name = CGImageMetadataTagCopyName(tag) as String?,
                      Converter.isPlace("\(prefix):\(name)") else { continue }
                CGImageMetadataRemoveTagWithPath(metadata, nil, "\(prefix):\(name)" as CFString)
            }
        }
        if dates != nil, let date = date(for: info) {
            let text = PhotoInfo.format.string(from: date) as CFString
            for (group, name) in [(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal),
                                  (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized),
                                  (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFDateTime)] {
                guard CGImageMetadataSetValueMatchingImageProperty(metadata, group, name, text) else { throw InfoError.notSaved }
            }
        }
        guard CGImageDestinationCopyImageSource(output, input, [kCGImageDestinationMetadata: metadata] as CFDictionary, nil) else {
            throw InfoError.unsupported
        }
    }
}
