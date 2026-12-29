import CoreImage
import Foundation
import ImageIO

/// The finished JPEG a camera stores inside a DNG next to the RAW data.
public struct EmbeddedPreview: Sendable {
    public let jpeg: Data
    public let width: Int
    public let height: Int

    public enum Failure: Error, Equatable { case notTIFF, truncated, unknownFormat }

    /// The largest JPEG preview in the file, or nil if there is none. Throws if there is a larger picture that it cannot read:
    /// going on without it would quietly give the copy other colours.
    public static func largest(in url: URL) throws -> EmbeddedPreview? {
        let tiff = try TIFF(Data(contentsOf: url, options: .alwaysMapped)), directories = try tiff.directories()
        let best = directories.filter(\.isJPEGPicture).max { $0.pixels < $1.pixels }
        guard !directories.contains(where: { $0.isUnknownPicture && $0.pixels > best?.pixels ?? 0 }) else { throw Failure.unknownFormat }
        guard let best else { return nil }
        return EmbeddedPreview(jpeg: try tiff.bytes(at: best.value(.stripOffsets), count: best.value(.stripByteCounts)),
                               width: best.value(.width), height: best.value(.height))
    }

    /// The camera's picture the way it is meant to be seen, `side` pixels long. Which way is up only the DNG knows, not the preview.
    public static func picture(in url: URL, side: Int) throws -> CGImage? {
        guard let preview = try largest(in: url), let source = CGImageSourceCreateWithData(preview.jpeg as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        let main = try TIFF(Data(contentsOf: url, options: .alwaysMapped)).directories()[0]
        let upright = CIImage(cgImage: small).oriented(CGImagePropertyOrientation(rawValue: UInt32(main.value(.orientation))) ?? .up)
        return CIContext().createCGImage(upright, from: upright.extent)
    }
}
