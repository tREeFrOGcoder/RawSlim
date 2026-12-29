import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RawSlimCore

@Suite(.enabled(if: Samples.available)) struct ConverterTests {
    let folder = TemporaryFolder()

    /// The way the system's RAW engine shows the DNG, small, right way up.
    static func rendered(_ dng: URL) throws -> CGImage { try thumbnail(dng) }

    static func thumbnail(_ url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 512,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        return try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
    }

    @Test(arguments: Samples.all) func keepsEverythingTheDNGKnew(dng: URL) async throws {
        let before = try PhotoFacts.read(dng)
        let result = try await Converter.convert(dng: dng, into: folder.url, name: "IMG_0001", place: nil)
        #expect(before.lost(in: result.facts) == [])
        #expect(result.facts == (try PhotoFacts.read(result.url)))
        #expect(result.bytes < 15_000_000 && result.bytes > 500_000)
        // The bare RAW engine's colours are up to 14 away from the camera's. Different photos are usually 30 and more apart.
        #expect(try #require(ImageCompare.meanDifference(Self.rendered(dng), Self.thumbnail(result.url))) < 20)
    }

    /// Not just the facts we compare on: every EXIF and camera-maker value the DNG had.
    @Test(arguments: Samples.all) func keepsEveryEXIFValue(dng: URL) async throws {
        let result = try await Converter.convert(dng: dng, into: folder.url, name: "IMG_0005", place: nil)
        for block in [kCGImagePropertyExifDictionary, kCGImagePropertyMakerAppleDictionary, kCGImagePropertyGPSDictionary] {
            #expect(Self.changed(from: dng, to: result.url, block) == [], "\(block)")
        }
        let offsets = try ExifOffsets.read(dng), after = Self.values(result.url, kCGImagePropertyExifDictionary)
        #expect(after["OffsetTime"] as? String == offsets.time && after["OffsetTimeOriginal"] as? String == offsets.original)
        #expect(after["OffsetTimeDigitized"] as? String == offsets.digitized)
    }

    static func values(_ url: URL, _ block: CFString) -> [String: Any] {
        let properties = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any]
        return properties?[block] as? [String: Any] ?? [:]
    }

    static func same(_ a: Any, _ b: Any?) -> Bool {
        if let a = a as? Double, let b = b as? Double { return abs(a - b) <= max(1e-6, abs(a) * 1e-4) }
        if let a = a as? [Double], let b = b as? [Double] { return a.count == b.count && zip(a, b).allSatisfy { same($0, $1) } }
        return b.map { (a as AnyObject).isEqual($0) } ?? false
    }

    @Test(arguments: Samples.all) func reusesTheCameraJPEGOnlyWhenItIsFullSize(dng: URL) async throws {
        let preview = try #require(try EmbeddedPreview.largest(in: dng))
        let fullSize = preview.width == (try PhotoFacts.read(dng)).pixelWidth
        let result = try await Converter.convert(dng: dng, into: folder.url, name: "IMG_0002", place: nil)
        #expect(result.source == (fullSize ? .embeddedJPEG : .rawRender))
        #expect(result.url.lastPathComponent == (fullSize ? "IMG_0002.JPG" : "IMG_0002.HEIC"))
        if fullSize {
            let camera = try #require(decode(preview.jpeg)), copy = try #require(decode(result.url))
            let difference = try #require(ImageCompare.meanDifference(camera, copy))
            #expect(difference < 0.5)
        }
    }

    /// The RAW engine alone makes these photos slightly greyer than what Photos has been showing, which is the camera's small picture.
    @Test(arguments: Samples.all) func aRenderLooksLikeTheCameraPicture(dng: URL) async throws {
        let result = try await Converter.convert(dng: dng, into: folder.url, name: "IMG_0009", place: nil)
        guard result.source == .rawRender else { return }
        let preview = try #require(try EmbeddedPreview.largest(in: dng))
        let camera = try #require(decode(preview.jpeg)), copy = try #require(decode(result.url))
        let difference = try #require(ImageCompare.meanDifference(camera, copy))
        #expect(difference < 2)   // 0.3 to 1.3 on 13 photos; the RAW engine alone is 2.6 to 8.5 away
    }

    /// In dim light the bare RAW engine is more than 12 away from the camera's picture, so a copy has to be recognised by the latter.
    @Test(arguments: Samples.all) func everyCopyIsRecognisedByTheCameraPicture(dng: URL) async throws {
        let copy = try await Converter.convert(dng: dng, into: folder.url, name: "IMG_0010", place: nil)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 512]
        let shown = try #require(CGImageSourceCreateWithURL(copy.url as CFURL, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options as CFDictionary) })
        let camera = try #require(try EmbeddedPreview.picture(in: dng, side: 512))
        #expect(ImageCompare.isSame(shown, camera, within: 4))
    }

    /// The RAW engine needs a thread of Swift's pool. Photos waiting for their turn must not take all of them.
    /// The time limit only rules out waiting forever: a simulated iPhone develops RAW photos slowly, and other tests do so as well.
    @Test(.timeLimit(.minutes(5))) func morePhotosThanThreadsStillFinish() async throws {
        let rendered = try Samples.all.filter { try EmbeddedPreview.largest(in: $0)?.width != PhotoFacts.read($0).pixelWidth }
        let dng = try #require(rendered.min { try PhotoFacts.read($0).pixelWidth < PhotoFacts.read($1).pixelWidth }, "need a sample with a small preview")
        let count = 2 * ProcessInfo.processInfo.activeProcessorCount, folder = folder.url
        let finished = try await withThrowingTaskGroup(of: Conversion.self) { group in
            for index in 0..<count { group.addTask { try await Converter.convert(dng: dng, into: folder, name: "\(index)", place: nil) } }
            return try await group.reduce(into: 0) { total, _ in total += 1 }
        }
        #expect(finished == count)
    }

    @Test func writesTheLibraryPlaceOnlyWhenTheFileHasNone() async throws {
        let place = Place(latitude: -33.5, longitude: 151.25, altitude: 30)
        let without = try #require(Samples.all.first { (try? PhotoFacts.read($0).latitude) == .some(nil) }, "need a sample without GPS")
        let filled = try await Converter.convert(dng: without, into: folder.url, name: "A", place: place).facts
        #expect(try abs(#require(filled.latitude) + 33.5) < 1e-5 && abs(#require(filled.longitude) - 151.25) < 1e-5)
        let with = try #require(Samples.all.first { (try? PhotoFacts.read($0).latitude) ?? nil != nil })
        let kept = try await Converter.convert(dng: with, into: folder.url, name: "B", place: place).facts
        #expect(try abs(#require(kept.latitude) - #require(PhotoFacts.read(with).latitude)) < 1e-6)
    }

    @Test func aBrokenDNGThrowsAndLeavesNothingBehind() async throws {
        let broken = folder.file("broken.dng")
        try Data(contentsOf: Samples.all[0]).prefix(3_000_000).write(to: broken)
        await #expect(throws: (any Error).self) { try await Converter.convert(dng: broken, into: folder.url, name: "C", place: nil) }
        #expect(folder.contents == ["broken.dng"])
    }

    @Test func aCompleteRenderKeepsItsPictureAndEverythingItSays() async throws {
        let dng = Samples.all[0], render = folder.file("FullSizeRender.jpg")
        let ready = try await Converter.convert(dng: dng, into: folder.url, name: "ready", place: nil)
        try FileManager.default.moveItem(at: ready.url, to: render)
        let result = try Converter.adopt(render: render, dng: dng, into: folder.url, name: "IMG_0003", place: nil)
        #expect(result.source == .phoneRender && result.url.lastPathComponent == "IMG_0003.JPG")
        #expect(try Self.pixels(render) == Self.pixels(result.url) && PhotoFacts.read(render).lost(in: result.facts) == [])
        for block in Self.blocks { #expect(Self.changed(from: render, to: result.url, block) == [], "\(block)") }
    }

    @Test func aRenderWithoutMetadataGetsItBackWithoutTouchingThePixels() throws {
        let dng = Samples.all[0], render = folder.file("FullSizeRender.jpg")
        let bare = testImage(width: 1600, height: 900)     // a 16:9 crop: smaller than the DNG on purpose
        try jpegData(bare).write(to: render)
        let result = try Converter.adopt(render: render, dng: dng, into: folder.url, name: "IMG_0004", place: nil)
        let before = try PhotoFacts.read(dng)
        #expect(result.facts.captureTime == before.captureTime && result.facts.utcOffset == before.utcOffset)
        #expect(result.facts.lens == before.lens && result.facts.model == before.model)
        #expect(try abs(#require(result.facts.latitude) - #require(before.latitude)) < 1e-6)
        #expect(result.facts.pixelWidth == 1600 && result.facts.pixelHeight == 900 && result.facts.orientation == 1)
        #expect(try Self.pixels(render) == Self.pixels(result.url))
        for block in Self.blocks { #expect(Self.changed(from: dng, to: result.url, block) == [], "\(block)") }
    }

    /// The phone's own finished pictures lack the time zone. Adding it must not touch what they already say.
    @Test func completingARenderChangesNothingItAlreadySaid() throws {
        let dng = Samples.all[0], render = folder.file("FullSizeRender.jpg"), facts = try PhotoFacts.read(dng)
        var said: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: facts.make, kCGImagePropertyTIFFModel: facts.model]]
        for block in Self.blocks { said[block] = Self.values(dng, block) }
        try jpegData(testImage(width: 1600, height: 900), properties: said).write(to: render)
        #expect(try PhotoFacts.read(render).utcOffset == nil)
        let result = try Converter.adopt(render: render, dng: dng, into: folder.url, name: "IMG_0008", place: nil)
        for block in Self.blocks { #expect(Self.changed(from: render, to: result.url, block) == [], "\(block)") }
        #expect(try result.facts.utcOffset == ExifOffsets.read(dng).original)
        #expect(try Self.pixels(render) == Self.pixels(result.url))
    }

    static var blocks: [CFString] { [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary] }

    /// Names of the values that are gone or different, leaving out the ones that describe the file and not the photo.
    static func changed(from a: URL, to b: URL, _ block: CFString) -> [String] {
        let before = values(a, block), after = values(b, block)
        let aboutTheFile = ["PixelXDimension", "PixelYDimension", "ColorSpace", "ExifVersion", "FlashPixVersion", "ComponentsConfiguration"]
        return before.keys.filter { !aboutTheFile.contains($0) && !same(before[$0]!, after[$0]) }.sorted()
    }

    static func pixels(_ url: URL) throws -> Data { try #require(decode(url)?.dataProvider?.data) as Data }

    @Test func aHEICRenderStaysHEIC() throws {
        let dng = Samples.all[0], render = folder.file("FullSizeRender.heic")
        let destination = try #require(CGImageDestinationCreateWithURL(render as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, testImage(width: 1600, height: 900), nil)
        #expect(CGImageDestinationFinalize(destination))
        let result = try Converter.adopt(render: render, dng: dng, into: folder.url, name: "IMG_0006", place: nil)
        let zone = try ExifOffsets.read(dng).original
        #expect(result.url.lastPathComponent == "IMG_0006.HEIC" && result.facts.utcOffset == zone && zone != nil)
        #expect(try Self.pixels(render) == Self.pixels(result.url))
    }

    @Test func aRenderGetsTheLibraryPlaceWhenNoFileHasOne() throws {
        let dng = try #require(Samples.all.first { (try? PhotoFacts.read($0).latitude) == .some(nil) }), render = folder.file("FullSizeRender.jpg")
        try jpegData(testImage(width: 1600, height: 900)).write(to: render)
        let facts = try Converter.adopt(render: render, dng: dng, into: folder.url, name: "IMG_0007", place: Place(latitude: 21.5, longitude: -157.75)).facts
        #expect(try abs(#require(facts.latitude) - 21.5) < 1e-5 && abs(#require(facts.longitude) + 157.75) < 1e-5)
    }
}
