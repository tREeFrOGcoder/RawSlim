import Foundation
import ImageIO

/// The time-zone tags of a DNG. ImageIO does not report them for DNG files, so anything that
/// copies metadata through ImageIO alone silently loses the time zone.
public struct ExifOffsets: Equatable, Sendable {
    public var time: String?
    public var original: String?
    public var digitized: String?

    public static func read(_ url: URL) throws -> ExifOffsets {
        let tiff = try TIFF(Data(contentsOf: url, options: .alwaysMapped))
        guard let block = try tiff.directory(at: tiff.uint32(4))[.exif]?.first else { return ExifOffsets() }
        let exif = try tiff.directory(at: block).texts
        return ExifOffsets(time: exif[.offsetTime], original: exif[.offsetTimeOriginal], digitized: exif[.offsetTimeDigitized])
    }

    var properties: [CFString: Any] {
        [kCGImagePropertyExifOffsetTime: time, kCGImagePropertyExifOffsetTimeOriginal: original,
         kCGImagePropertyExifOffsetTimeDigitized: digitized].compactMapValues { $0 }
    }
}
