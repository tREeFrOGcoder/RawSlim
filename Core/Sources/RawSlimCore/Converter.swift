import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PixelSource: String, Codable, Sendable { case phoneRender, embeddedJPEG, rawRender }

/// Where the photo library says a photo was taken.
public struct Place: Codable, Equatable, Sendable {
    public var latitude: Double, longitude: Double, altitude: Double?
    public init(latitude: Double, longitude: Double, altitude: Double? = nil) {
        self.latitude = latitude; self.longitude = longitude; self.altitude = altitude
    }
}

public struct Conversion: Sendable {
    public let url: URL
    public let source: PixelSource
    public let bytes: Int64
    public let facts: PhotoFacts
}

public enum Converter {
    public enum Failure: Error, Equatable {
        case unreadable, cannotRender, cannotWrite, lost([String])
        /// The picture inside the RAW file is much smaller than the RAW one.
        case smallPicture
    }

    /// Unedited RAW photo: turn the DNG into a finished JPEG (or HEIC when it must be rendered).
    public static func convert(dng: URL, into folder: URL, name: String, place: Place?) async throws -> Conversion {
        if let copy = try autoreleasepool(invoking: { try reuseCameraPicture(of: dng, into: folder, name: name, place: place) }) { return copy }
        return try await withCheckedThrowingContinuation { finished in
            rendering.async {
                finished.resume(with: Result { try autoreleasepool { try develop(dng, into: folder, name: name, place: place) } })
            }
        }
    }

    /// One at a time: rendering 48 megapixels takes about 2 GB of memory, and iOS ends apps that use too much.
    /// A queue and not a lock: the RAW engine needs one of Swift's own threads itself and hangs when all of them are waiting here.
    private static let rendering = DispatchQueue(label: "rawslim.rendering", qos: .userInitiated)

    /// The camera's own JPEG with everything the DNG knows, or nil if it is smaller than the RAW picture.
    private static func reuseCameraPicture(of dng: URL, into folder: URL, name: String, place: Place?) throws -> Conversion? {
        let known = try Known(dng, place: place)
        guard let preview = try EmbeddedPreview.largest(in: dng), preview.width == known.facts.pixelWidth, preview.height == known.facts.pixelHeight,
              let camera = CGImageSourceCreateWithData(preview.jpeg as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return try write(.jpeg, to: folder.appendingPathComponent(name + ".JPG"), as: .embeddedJPEG, expecting: known.facts) { destination in
            CGImageDestinationAddImageFromSource(destination, camera, 0, known.properties as CFDictionary)
            known.addGainMap(to: destination)
            return CGImageDestinationFinalize(destination)
        }
    }

    private static func develop(_ dng: URL, into folder: URL, name: String, place: Place?) throws -> Conversion {
        let known = try Known(dng, place: place), preview = try EmbeddedPreview.largest(in: dng)
        // The look of a picture this small would leave halos around every edge. Apple ProRAW has 3000 pixels for at most 8064.
        if let preview, preview.width * 3 < known.facts.pixelWidth { throw Failure.smallPicture }
        let image = try render(dng, like: preview)
        return try write(.heic, to: folder.appendingPathComponent(name + ".HEIC"), as: .rawRender, expecting: known.facts) { destination in
            let options = known.properties.merging([kCGImageDestinationLossyCompressionQuality: 0.9]) { $1 }
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            known.addGainMap(to: destination)
            return CGImageDestinationFinalize(destination)
        }
    }

    /// Edited or auto-cropped RAW photo: keep the picture the phone already rendered and only add what it does not say about the photo.
    public static func adopt(render: URL, dng: URL, into folder: URL, name: String, place: Place?) throws -> Conversion {
        let original = try PhotoFacts.read(dng), rendered = try PhotoFacts.read(render)
        // The crop changes the size, and an edited picture brings its own HDR map or none.
        var expected = original
        (expected.pixelWidth, expected.pixelHeight, expected.orientation) = (rendered.pixelWidth, rendered.pixelHeight, rendered.orientation)
        expected.hasGainMap = rendered.hasGainMap
        expected.details.merge(rendered.details) { $1 }

        guard let source = CGImageSourceCreateWithURL(render as CFURL, nil), let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { throw Failure.unreadable }
        let url = folder.appendingPathComponent(name + (type.conforms(to: .jpeg) ? ".JPG" : type.conforms(to: .heic) ? ".HEIC" : ".\(type.preferredFilenameExtension ?? "img")"))

        let tags = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap(CGImageMetadataCreateMutableCopy) ?? CGImageMetadataCreateMutable()
        try complete(tags, from: dng, place: original.latitude == nil && rendered.latitude == nil ? place : nil)
        return try write(type, to: url, as: .phoneRender, expecting: expected) { destination in
            // Copies the compressed picture as it is and only replaces the metadata. `tags` already holds the
            // render's own metadata; asking ImageIO to merge instead silently drops most of it for HEIC.
            let options: [CFString: Any] = [kCGImageDestinationMetadata: tags, kCGImageDestinationMergeMetadata: false]
            return CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil)
        }
    }

    // MARK: - Pieces

    /// Everything a finished picture takes over from its DNG.
    private struct Known {
        let facts: PhotoFacts
        let properties: [CFString: Any]
        private let gainMap: (type: CFString, map: CFDictionary)?

        init(_ dng: URL, place: Place?) throws {
            facts = try PhotoFacts.read(dng)
            guard let raw = CGImageSourceCreateWithURL(dng as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let everything = CGImageSourceCopyPropertiesAtIndex(raw, 0, nil) as? [CFString: Any] else { throw Failure.unreadable }
            properties = try metadata(of: dng, everything, place: facts.latitude == nil ? place : nil)
            // A DNG can report its HDR map in Apple's form and in the ISO form. iOS refuses to write a picture with both.
            gainMap = PhotoFacts.gainMapTypes.lazy.compactMap { type in
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(raw, 0, type).map { (type, $0) }
            }.first
        }

        func addGainMap(to destination: CGImageDestination) {
            if let gainMap { CGImageDestinationAddAuxiliaryDataInfo(destination, gainMap.type, gainMap.map) }
        }
    }

    /// Adds what a finished picture does not say about the photo. What it does say stays as it is, and tags move over whole:
    /// ImageIO cuts numbers off when it is handed a decimal for a picture it copies, so f/1.78 would become f/1.
    private static func complete(_ tags: CGMutableImageMetadata, from dng: URL, place: Place?) throws {
        guard let raw = CGImageSourceCreateWithURL(dng as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let known = CGImageSourceCopyMetadataAtIndex(raw, 0, nil).flatMap(CGImageMetadataCopyTags) as? [CGImageMetadataTag]
        else { throw Failure.unreadable }
        let aboutTheFile = ["exif:PixelXDimension", "exif:PixelYDimension", "exif:ColorSpace", "exif:ComponentsConfiguration"]
        let useful = ["tiff:Make", "tiff:Model", "xmp:CreateDate", "xmp:ModifyDate", "xmp:CreatorTool", "xmp:Label", "xmp:Rating", "photoshop:DateCreated",
                      "dc:title", "dc:creator", "dc:rights", "dc:description", "dc:subject",
                      "photoshop:Headline", "photoshop:Credit", "photoshop:Source", "photoshop:City", "photoshop:State", "photoshop:Country"]
        let usefulGroups = ["exif", "exifEX", "aux", "lr", "Iptc4xmpCore", "Iptc4xmpExt", "xmpRights"]
        for tag in known {
            guard let prefix = CGImageMetadataTagCopyPrefix(tag), let name = CGImageMetadataTagCopyName(tag), let namespace = CGImageMetadataTagCopyNamespace(tag) else { continue }
            let path = "\(prefix):\(name)"
            guard useful.contains(path) || (usefulGroups.contains(prefix as String) && !aboutTheFile.contains(path)),
                  CGImageMetadataCopyTagWithPath(tags, nil, path as CFString) == nil else { continue }
            CGImageMetadataRegisterNamespaceForPrefix(tags, namespace, prefix, nil)   // without this, ImageIO drops tags from groups it does not know, such as Lightroom's
            CGImageMetadataSetTagWithPath(tags, nil, path as CFString, tag)
        }
        for (key, value) in try ExifOffsets.read(dng).properties where CGImageMetadataCopyTagMatchingImageProperty(tags, kCGImagePropertyExifDictionary, key) == nil {
            CGImageMetadataSetValueMatchingImageProperty(tags, kCGImagePropertyExifDictionary, key, value as CFTypeRef)
        }
        for (key, value) in place.map(gps) ?? [:] {
            CGImageMetadataSetValueMatchingImageProperty(tags, kCGImagePropertyGPSDictionary, key, value as CFTypeRef)
        }
    }

    /// The RAW engine's picture with the look of the camera's own smaller one, in sensor orientation so that it lines up
    /// with the DNG's gain map and orientation tag.
    private static func render(_ dng: URL, like preview: EmbeddedPreview?) throws -> CGImage {
        guard let filter = CIRAWFilter(imageURL: dng) else { throw Failure.cannotRender }
        filter.orientation = .up
        guard var picture = filter.outputImage, let space = CGColorSpace(name: CGColorSpace.displayP3) else { throw Failure.cannotRender }
        if let preview, let camera = CIImage(data: preview.jpeg) {
            picture = Look.transfer(from: camera, to: picture) ?? picture
        }
        let context = CIContext(options: [.cacheIntermediates: false])
        guard let image = context.createCGImage(picture, from: picture.extent, format: .RGBA8, colorSpace: space) else { throw Failure.cannotRender }
        return image
    }

    /// The parts of the DNG's metadata that make sense in a finished picture.
    private static func metadata(of dng: URL, _ everything: [CFString: Any], place: Place?) throws -> [CFString: Any] {
        var kept: [CFString: Any] = [:]
        for key in [kCGImagePropertyOrientation, kCGImagePropertyExifDictionary, kCGImagePropertyMakerAppleDictionary,
                    kCGImagePropertyIPTCDictionary, kCGImagePropertyGPSDictionary] { kept[key] = everything[key] }
        let tiff = everything[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let useful = [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFSoftware, kCGImagePropertyTIFFDateTime,
                      kCGImagePropertyTIFFHostComputer, kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright,
                      kCGImagePropertyTIFFImageDescription, kCGImagePropertyTIFFOrientation]
        kept[kCGImagePropertyTIFFDictionary] = tiff.filter { useful.contains($0.key) }
        let exif = everything[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        kept[kCGImagePropertyExifDictionary] = exif.merging(try ExifOffsets.read(dng).properties) { $1 }
        if let place { kept[kCGImagePropertyGPSDictionary] = gps(place) }
        return kept
    }

    private static func gps(_ place: Place) -> [CFString: Any] {
        var gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: abs(place.latitude), kCGImagePropertyGPSLatitudeRef: place.latitude < 0 ? "S" : "N",
            kCGImagePropertyGPSLongitude: abs(place.longitude), kCGImagePropertyGPSLongitudeRef: place.longitude < 0 ? "W" : "E",
        ]
        if let altitude = place.altitude {
            gps[kCGImagePropertyGPSAltitude] = abs(altitude)
            gps[kCGImagePropertyGPSAltitudeRef] = altitude < 0 ? 1 : 0
        }
        return gps
    }

    /// Writes a picture, reads it back, and only hands it over if nothing is missing.
    private static func write(_ type: UTType, to url: URL, as source: PixelSource, expecting before: PhotoFacts,
                              _ fill: (CGImageDestination) -> Bool) throws -> Conversion {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw Failure.cannotWrite }
        do {
            guard fill(destination) else { throw Failure.cannotWrite }
            let facts = try PhotoFacts.read(url), lost = before.lost(in: facts)
            guard lost.isEmpty else { throw Failure.lost(lost) }
            return Conversion(url: url, source: source, bytes: try size(of: url), facts: facts)
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    private static func size(of url: URL) throws -> Int64 {
        Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
}
