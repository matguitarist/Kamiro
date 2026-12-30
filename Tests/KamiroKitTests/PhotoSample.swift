import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A Display P3 photo with a date, a camera, a position and a city, stored on its side
/// (orientation 6) like a phone's portrait: `width` x `height` pixels in the file.
func photo(_ name: String, in folder: URL, width: Int = 120, height: Int = 80, quality: Double = 1) throws -> URL {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    // Fine stripes, so the file has something to compress.
    for x in 0..<width {
        context.setFillColor(CGColor(red: Double(x * 37 % 256) / 255, green: Double(x * 91 % 256) / 255, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: x, y: 0, width: 1, height: height))
    }
    let url = folder.appending(path: name)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, [
        kCGImageDestinationLossyCompressionQuality: quality,
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:01:02 03:04:05"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "TestCam"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 45.5, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: 73.5, kCGImagePropertyGPSLongitudeRef: "W"],
        kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Montréal"],
    ] as [CFString: Any] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return url
}

/// What a picture file says about its photo.
struct PhotoDetails {
    var date: String?, camera: String?, city: String?, profile: String?
    var hasPlace = false
    var orientation = 1, width = 0, height = 0

    init(_ url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
        date = (all[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String
        camera = (all[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String
        city = (all[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?[kCGImagePropertyIPTCCity] as? String
        profile = all[kCGImagePropertyProfileName] as? String
        hasPlace = all[kCGImagePropertyGPSDictionary] != nil
        orientation = all[kCGImagePropertyOrientation] as? Int ?? 1
        width = all[kCGImagePropertyPixelWidth] as? Int ?? 0
        height = all[kCGImagePropertyPixelHeight] as? Int ?? 0
    }
}
