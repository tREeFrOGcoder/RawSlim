import Foundation
import ImageIO

/// What a photo file says about itself.
public struct PhotoFacts: Codable, Equatable, Sendable {
    public var pixelWidth = 0
    public var pixelHeight = 0
    public var orientation = 1
    public var captureTime: String?
    public var subsecond: String?
    public var utcOffset: String?
    public var latitude: Double?
    public var longitude: Double?
    public var altitude: Double?
    public var make: String?
    public var model: String?
    public var lens: String?
    public var hasGainMap = false
    /// Every other camera and GPS value, by tag name.
    public var details: [String: Detail] = [:]

    public enum Detail: Codable, Equatable, Sendable {
        case text(String), numbers([Double])

        init?(_ value: Any) {
            if let number = value as? Double { self = .numbers([number]) }
            else if let numbers = value as? [Double] { self = .numbers(numbers) }
            else if let text = value as? String { self = .text(text) }
            else { return nil }
        }

        /// Rewriting a file may round a number, but by far less than this.
        func matches(_ other: Detail?) -> Bool {
            guard case .numbers(let mine) = self, case .numbers(let others)? = other else { return self == other }
            return mine.count == others.count && zip(mine, others).allSatisfy { abs($0 - $1) <= max(1e-6, abs($0) * 1e-3) }
        }
    }

    public init() {}

    public enum Failure: Error { case unreadable }

    public static func read(_ url: URL) throws -> PhotoFacts {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw Failure.unreadable }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]

        var facts = PhotoFacts()
        let raw = try? TIFF(Data(contentsOf: url, options: .alwaysMapped))   // nil for JPEG and HEIC
        (facts.pixelWidth, facts.pixelHeight) = (width, height)
        if let size = try raw?.rawSize() { (facts.pixelWidth, facts.pixelHeight) = (size[0], size[1]) }
        facts.orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        facts.captureTime = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        facts.subsecond = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String
        facts.utcOffset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String ?? (try? ExifOffsets.read(url))?.original
        facts.lens = exif[kCGImagePropertyExifLensModel] as? String
        facts.make = tiff[kCGImagePropertyTIFFMake] as? String
        facts.model = tiff[kCGImagePropertyTIFFModel] as? String
        if let latitude = gps[kCGImagePropertyGPSLatitude] as? Double, let longitude = gps[kCGImagePropertyGPSLongitude] as? Double {
            facts.latitude = gps[kCGImagePropertyGPSLatitudeRef] as? String == "S" ? -latitude : latitude
            facts.longitude = gps[kCGImagePropertyGPSLongitudeRef] as? String == "W" ? -longitude : longitude
        }
        if let altitude = gps[kCGImagePropertyGPSAltitude] as? Double {
            facts.altitude = gps[kCGImagePropertyGPSAltitudeRef] as? Int == 1 ? -altitude : altitude
        }
        facts.hasGainMap = gainMapTypes.contains { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil }
        for (key, value) in exif.merging(gps, uniquingKeysWith: { first, _ in first }) where !notDetails.contains(key) {
            facts.details[key as String] = Detail(value)
        }
        return facts
    }

    /// Tags that describe the file, the sensor or the receiver rather than the photo, and tags that have a fact of their own.
    private static var notDetails: Set<CFString> { [
        kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace, kCGImagePropertyExifVersion,
        kCGImagePropertyExifFlashPixVersion, kCGImagePropertyExifComponentsConfiguration, kCGImagePropertyExifCompressedBitsPerPixel,
        kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifOffsetTimeOriginal,
        kCGImagePropertyExifCFAPattern, kCGImagePropertyExifImageUniqueID, kCGImagePropertyGPSProcessingMethod,
        kCGImagePropertyExifLensModel, kCGImagePropertyGPSLatitude, kCGImagePropertyGPSLatitudeRef, kCGImagePropertyGPSLongitude,
        kCGImagePropertyGPSLongitudeRef, kCGImagePropertyGPSAltitude, kCGImagePropertyGPSAltitudeRef,
    ] }

    static var gainMapTypes: [CFString] { [kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap] }

    /// Width and height as shown on screen.
    var shownSize: [Int] { orientation >= 5 ? [pixelHeight, pixelWidth] : [pixelWidth, pixelHeight] }

    /// Names of the facts that `copy` lost or changed. Facts the copy gained are fine.
    public func lost(in copy: PhotoFacts) -> [String] {
        func differs<T: Equatable>(_ key: KeyPath<PhotoFacts, T?>) -> Bool { self[keyPath: key] != nil && self[keyPath: key] != copy[keyPath: key] }
        func moved(_ key: KeyPath<PhotoFacts, Double?>, by tolerance: Double) -> Bool {
            guard let value = self[keyPath: key] else { return false }
            guard let other = copy[keyPath: key] else { return true }
            return abs(value - other) > tolerance
        }
        var names: [String] = []
        if shownSize != copy.shownSize { names.append("size") }
        if differs(\.captureTime) { names.append("captureTime") }
        if differs(\.subsecond) { names.append("subsecond") }
        if differs(\.utcOffset) { names.append("utcOffset") }
        if moved(\.latitude, by: 1e-5) || moved(\.longitude, by: 1e-5) { names.append("place") }
        if moved(\.altitude, by: 1) { names.append("altitude") }
        if differs(\.make) { names.append("make") }
        if differs(\.model) { names.append("model") }
        if differs(\.lens) { names.append("lens") }
        if hasGainMap && !copy.hasGainMap { names.append("hdr") }
        return names + details.filter { !$0.value.matches(copy.details[$0.key]) }.keys.sorted()
    }
}
