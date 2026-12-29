import Foundation
import ImageIO
import Testing
@testable import RawSlimCore

@Suite struct PhotoFactsTests {
    let folder = TemporaryFolder()

    static var full: [CFString: Any] { [
        kCGImagePropertyOrientation: 6,
        kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:12:21 17:03:09", kCGImagePropertyExifSubsecTimeOriginal: "332",
            kCGImagePropertyExifOffsetTimeOriginal: "-10:00", kCGImagePropertyExifLensModel: "back camera 6.765mm f/1.78",
        ] as [CFString: Any],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Apple", kCGImagePropertyTIFFModel: "iPhone 15 Pro Max"] as [CFString: Any],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 33.5, kCGImagePropertyGPSLatitudeRef: "S",
            kCGImagePropertyGPSLongitude: 157.25, kCGImagePropertyGPSLongitudeRef: "W",
            kCGImagePropertyGPSAltitude: 12.0, kCGImagePropertyGPSAltitudeRef: 1,
        ] as [CFString: Any],
    ] }

    func write(_ properties: [CFString: Any]) throws -> URL {
        let url = folder.file("\(UUID().uuidString).jpg")
        try jpegData(testImage(width: 400, height: 300), properties: properties).write(to: url); return url
    }

    @Test func readsTimeZonePlaceAndLens() throws {
        let facts = try PhotoFacts.read(write(Self.full))
        #expect(facts.pixelWidth == 400 && facts.pixelHeight == 300 && facts.orientation == 6)
        #expect(facts.captureTime == "2026:12:21 17:03:09" && facts.subsecond == "332" && facts.utcOffset == "-10:00")
        #expect(facts.make == "Apple" && facts.model == "iPhone 15 Pro Max" && facts.lens == "back camera 6.765mm f/1.78")
        #expect(!facts.hasGainMap)
    }

    @Test func southWestAndBelowSeaLevelAreNegative() throws {
        let facts = try PhotoFacts.read(write(Self.full))
        #expect(try abs(#require(facts.latitude) + 33.5) < 1e-6)
        #expect(try abs(#require(facts.longitude) + 157.25) < 1e-6)
        #expect(try abs(#require(facts.altitude) + 12) < 1e-3)
    }

    @Test func unreadableFilesThrow() throws {
        let url = folder.file("junk.jpg"); try Data("not a photo".utf8).write(to: url)
        #expect(throws: (any Error).self) { try PhotoFacts.read(url) }
    }

    @Test func namesEveryFactThatWasLost() throws {
        let original = try PhotoFacts.read(write(Self.full))
        var copy = original
        #expect(original.lost(in: copy) == [])
        copy.utcOffset = nil; copy.latitude = nil; copy.captureTime = "2026:12:21 17:03:10"
        #expect(Set(original.lost(in: copy)) == ["utcOffset", "place", "captureTime"])
        copy = original; copy.lens = nil; copy.model = "x"; copy.subsecond = "3"
        #expect(Set(original.lost(in: copy)) == ["lens", "model", "subsecond"])
    }

    /// The app checks every copy on the phone, so damage like f/1.78 turning into f/1 has to show up there, not only in tests.
    @Test func aDamagedCameraOrGPSValueIsALoss() throws {
        func facts(aperture: Double?, direction: Double) throws -> PhotoFacts {
            var all = Self.full, exif = all[kCGImagePropertyExifDictionary] as! [CFString: Any], gps = all[kCGImagePropertyGPSDictionary] as! [CFString: Any]
            exif[kCGImagePropertyExifFNumber] = aperture; exif[kCGImagePropertyExifISOSpeedRatings] = [100]; gps[kCGImagePropertyGPSImgDirection] = direction
            all[kCGImagePropertyExifDictionary] = exif; all[kCGImagePropertyGPSDictionary] = gps
            return try PhotoFacts.read(write(all))
        }
        let original = try facts(aperture: 1.78, direction: 178.398)
        #expect(original.lost(in: try facts(aperture: 1.780001, direction: 178.398)) == [])
        #expect(original.lost(in: try facts(aperture: 1, direction: 178)) == ["FNumber", "ImgDirection"])
        #expect(original.lost(in: try facts(aperture: nil, direction: 178.398)) == ["FNumber"])
    }

    @Test func gainingAFactIsNotALoss() {
        let original = PhotoFacts()
        var copy = original; copy.latitude = 1; copy.longitude = 2; copy.hasGainMap = true; copy.utcOffset = "+08:00"
        #expect(original.lost(in: copy) == [])
    }

    @Test func losingHDRIsALoss() {
        var original = PhotoFacts(); original.hasGainMap = true
        #expect(original.lost(in: PhotoFacts()) == ["hdr"])
    }

    @Test func aRotatedCopyMustShowTheSameWayUp() {
        var original = PhotoFacts(); original.pixelWidth = 4032; original.pixelHeight = 3024; original.orientation = 6
        var baked = original; baked.pixelWidth = 3024; baked.pixelHeight = 4032; baked.orientation = 1
        #expect(original.lost(in: baked) == [])
        var sideways = original; sideways.orientation = 1
        #expect(original.lost(in: sideways) == ["size"])
    }

    @Test(.enabled(if: Samples.available), arguments: Samples.all) func realDNGsHaveTimeZoneAndHDR(dng: URL) throws {
        let facts = try PhotoFacts.read(dng)
        #expect(facts.captureTime != nil && facts.utcOffset != nil && facts.hasGainMap)
        #expect(try [facts.pixelWidth, facts.pixelHeight] == TIFF(Data(contentsOf: dng, options: .alwaysMapped)).rawSize())
    }
}

/// Asked for the size of a DNG, the Mac answers with the RAW data and iOS with the preview, which can be smaller. RawSlim looks for itself.
@Suite struct RAWSizeTests {
    static let preview = FakeDNG.Directory(width: 3000, height: 2250), mask = FakeDNG.Directory(width: 5000, height: 5000, photometric: 52527)

    @Test(arguments: [false, true]) func isTheSizeOfTheRAWDataAndNotOfThePreview(bigEndian: Bool) throws {
        let raw = FakeDNG.Directory(width: 4032, height: 3024, photometric: 34892)
        let file = FakeDNG(main: Self.preview, children: [Self.mask, raw], bigEndian: bigEndian).data()
        #expect(try TIFF(file).rawSize() == [4032, 3024])
    }

    @Test(arguments: [false, true]) func leavesOutTheMarginOfTheSensor(bigEndian: Bool) throws {
        let raw = FakeDNG.Directory(width: 4224, height: 3100, photometric: 32803, crop: [4032, 3024])
        #expect(try TIFF(FakeDNG(main: Self.preview, children: [raw], bigEndian: bigEndian).data()).rawSize() == [4032, 3024])
    }

    /// A damaged file may fail, but it must not take the app down.
    @Test func impossibleSizesInADamagedFileDoNoHarm() throws {
        let raw = FakeDNG.Directory(width: 4032, height: 3024, photometric: 34892, crop: [4000])
        #expect(try TIFF(FakeDNG(main: Self.preview, children: [raw]).data()).rawSize() == [4032, 3024])
        let huge = FakeDNG.Directory(width: 0xFFFF_FFFF, height: 0xFFFF_FFFF)
        #expect(try TIFF(FakeDNG(main: huge, children: [Self.preview]).data()).directories().filter(\.isJPEGPicture).max { $0.pixels < $1.pixels }?.value(.width) == 0xFFFF_FFFF)
    }

    @Test func aTIFFWithoutRAWDataHasNone() throws {
        #expect(try TIFF(FakeDNG(main: Self.preview).data()).rawSize() == nil)
    }
}

/// Apple's ImageIO leaves the time-zone tags out when it reads a DNG, so RawSlim reads them itself.
@Suite struct ExifOffsetsTests {
    let folder = TemporaryFolder()

    @Test(arguments: [false, true]) func readsTheTimeZoneTagsOfADNG(bigEndian: Bool) throws {
        let url = folder.file("a.dng")
        try FakeDNG(main: .init(width: 8, height: 8), offsets: [0x9010: "-10:00", 0x9011: "+08:00", 0x9012: "+05:30"], bigEndian: bigEndian).data().write(to: url)
        #expect(try ExifOffsets.read(url) == ExifOffsets(time: "-10:00", original: "+08:00", digitized: "+05:30"))
    }

    @Test func aDNGWithoutThemHasNone() throws {
        let url = folder.file("a.dng"); try FakeDNG(main: .init(width: 8, height: 8)).data().write(to: url)
        #expect(try ExifOffsets.read(url) == ExifOffsets(time: nil, original: nil, digitized: nil))
    }
}

@Suite struct AssetFactsTests {
    static func sample() -> AssetFacts {
        var a = AssetFacts()
        a.creationDate = Date(timeIntervalSince1970: 1_790_000_000.332); a.latitude = 21.3; a.longitude = -157.8
        a.isFavorite = true; a.isHidden = true; a.albums = ["A", "B"]; a.pixelWidth = 4032; a.pixelHeight = 2268
        a.caption = "beach"; a.keywords = ["sea"]; a.rating = 4
        return a
    }

    @Test func anIdenticalCopyLosesNothing() { #expect(Self.sample().lost(in: Self.sample()) == []) }

    @Test func namesEveryFactThatWasLost() {
        var copy = Self.sample(); copy.isFavorite = false; copy.isHidden = false; copy.albums = ["A"]; copy.caption = nil
        copy.keywords = []; copy.rating = 0; copy.latitude = nil; copy.longitude = nil; copy.pixelHeight = 3024
        copy.creationDate = copy.creationDate?.addingTimeInterval(3600)
        #expect(Set(Self.sample().lost(in: copy)) == ["favorite", "hidden", "albums", "caption", "keywords", "rating", "place", "size", "date"])
    }

    @Test func toleratesRoundingButNotRealShifts() {
        var copy = Self.sample(); copy.creationDate = copy.creationDate?.addingTimeInterval(0.0004); copy.latitude = 21.300_001
        #expect(Self.sample().lost(in: copy) == [])
        copy = Self.sample(); copy.creationDate = copy.creationDate?.addingTimeInterval(0.4)
        #expect(Self.sample().lost(in: copy) == ["date"])
        copy = Self.sample(); copy.longitude = -157.794   // about 600 m, the size of the China map shift
        #expect(Self.sample().lost(in: copy) == ["place"])
    }

    @Test func aDifferentTimeZoneIsALossButAnUnknownOneIsNot() {
        var original = Self.sample(), copy = original
        original.utcOffset = 28800; copy.utcOffset = -28800
        #expect(original.lost(in: copy) == ["time zone"])
        copy.utcOffset = nil
        #expect(original.lost(in: copy) == ["time zone"])
        original.utcOffset = nil; copy.utcOffset = 28800     // before iOS 27.3 the library does not tell
        #expect(original.lost(in: copy) == [])
    }

    /// Someone took it off in Photos, but it is still in the RAW file and the copy picks it up from there.
    @Test func whatWasRemovedMustNotComeBack() {
        let original = AssetFacts()
        var copy = original; copy.latitude = 21.3; copy.longitude = -157.8
        #expect(original.lost(in: copy) == ["place"])
        copy = original; copy.caption = "beach"; copy.keywords = ["sea"]
        #expect(original.lost(in: copy) == ["caption", "keywords"])
    }

    @Test func extraAlbumsAreFine() {
        var copy = Self.sample(); copy.albums.insert("RawSlim")
        #expect(Self.sample().lost(in: copy) == [])
    }
}
