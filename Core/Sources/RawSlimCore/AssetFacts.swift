import Foundation

/// What the photo library says about a photo, beyond the file itself.
public struct AssetFacts: Codable, Equatable, Sendable {
    public var creationDate: Date?
    /// Seconds from GMT where and when the photo was taken.
    public var utcOffset: Int?
    public var latitude: Double?
    public var longitude: Double?
    public var isFavorite = false
    public var isHidden = false
    public var albums: Set<String> = []
    public var pixelWidth = 0
    public var pixelHeight = 0
    public var caption: String?
    public var keywords: Set<String> = []
    public var rating = 0

    public init() {}

    /// What `copy` lost or changed, in words the app shows. What someone took off in Photos can still be in the RAW file and must not come back.
    /// Extra albums are fine, and so is a time zone the library did not know.
    public func lost(in copy: AssetFacts) -> [String] {
        var names: [String] = []
        if let date = creationDate, copy.creationDate.map({ abs($0.timeIntervalSince(date)) > 0.01 }) ?? true { names.append("date") }
        if let utcOffset, utcOffset != copy.utcOffset { names.append("time zone") }
        if let latitude, let longitude {
            // 0.00001 degrees is about one metre
            if let otherLatitude = copy.latitude, let otherLongitude = copy.longitude,
               abs(latitude - otherLatitude) <= 1e-5, abs(longitude - otherLongitude) <= 1e-5 {} else { names.append("place") }
        } else if copy.latitude != nil || copy.longitude != nil { names.append("place") }
        if isFavorite != copy.isFavorite { names.append("favorite") }
        if isHidden != copy.isHidden { names.append("hidden") }
        if !albums.isSubset(of: copy.albums) { names.append("albums") }
        if [pixelWidth, pixelHeight] != [copy.pixelWidth, copy.pixelHeight] { names.append("size") }
        if (caption ?? "") != (copy.caption ?? "") { names.append("caption") }
        if keywords != copy.keywords { names.append("keywords") }
        if rating != copy.rating { names.append("rating") }
        return names
    }
}
