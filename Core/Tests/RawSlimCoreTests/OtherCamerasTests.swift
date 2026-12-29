import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RawSlimCore

/// DNGs from other phones, cameras and apps. They are in the public domain, and tools/get_samples.sh downloads them.
enum PublicSamples {
    static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Samples").standardized
    static var available: Bool { FileManager.default.fileExists(atPath: url("iPhone 12 Pro ProRAW").path) }
    static func url(_ name: String) -> URL { folder.appending(path: name + ".dng") }

    /// The Lightroom sample with everything a photographer can write about a photo. The new text fills the room of the old one, so nothing else in the file moves.
    static func lightroomWithWords(in folder: TemporaryFolder) throws -> URL {
        let text = Data("""
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about=""
        xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
        xmlns:lr="http://ns.adobe.com/lightroom/1.0/" xmlns:Iptc4xmpCore="http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/"
        xmlns:Iptc4xmpExt="http://iptc.org/std/Iptc4xmpExt/2008-02-29/" xmlns:xmpRights="http://ns.adobe.com/xap/1.0/rights/"
        xmp:Label="Red" xmp:Rating="3" photoshop:Headline="Headline" photoshop:Credit="Credit" photoshop:Source="Source" photoshop:City="City"
        photoshop:State="State" photoshop:Country="Country" Iptc4xmpCore:Location="Beach">
        <dc:title><rdf:Alt><rdf:li xml:lang="x-default">Title</rdf:li></rdf:Alt></dc:title>
        <dc:rights><rdf:Alt><rdf:li xml:lang="x-default">Rights</rdf:li></rdf:Alt></dc:rights>
        <dc:description><rdf:Alt><rdf:li xml:lang="x-default">Caption</rdf:li></rdf:Alt></dc:description>
        <xmpRights:UsageTerms><rdf:Alt><rdf:li xml:lang="x-default">Terms</rdf:li></rdf:Alt></xmpRights:UsageTerms>
        <dc:creator><rdf:Seq><rdf:li>Name</rdf:li></rdf:Seq></dc:creator><dc:subject><rdf:Bag><rdf:li>Birds</rdf:li></rdf:Bag></dc:subject>
        <lr:hierarchicalSubject><rdf:Bag><rdf:li>Animals|Birds</rdf:li></rdf:Bag></lr:hierarchicalSubject>
        <Iptc4xmpExt:PersonInImage><rdf:Bag><rdf:li>Friend</rdf:li></rdf:Bag></Iptc4xmpExt:PersonInImage></rdf:Description></rdf:RDF></x:xmpmeta>
        """.utf8)
        var data = try Data(contentsOf: url("Lightroom"))
        let old = try #require(data.range(of: Data("<x:xmpmeta".utf8))).lowerBound ..< #require(data.range(of: Data("</x:xmpmeta>".utf8))).upperBound
        try #require(text.count <= old.count)
        data.replaceSubrange(old, with: text + Data(repeating: 0x20, count: old.count - text.count))
        let changed = folder.file("words.dng")
        try data.write(to: changed)
        return changed
    }
}

/// Without them most tests are skipped, and that must not look like success.
@Test func theSamplesAreThere() { #expect(PublicSamples.available, "run tools/get_samples.sh first") }

@Suite(.enabled(if: PublicSamples.available, "run tools/get_samples.sh first")) struct OtherCamerasTests {
    let folder = TemporaryFolder()

    @Test(arguments: [
        ("iPhone 12 Pro ProRAW", PixelSource.embeddedJPEG), ("Lightroom", .embeddedJPEG),
        ("iPhone 8", .rawRender),   // no picture inside, so the RAW engine's is what Photos shows
    ]) func isConvertedWithoutLosingAnything(name: String, source: PixelSource) async throws {
        let dng = PublicSamples.url(name)
        let result = try await Converter.convert(dng: dng, into: folder.url, name: "IMG_1", place: nil)
        #expect(result.source == source)
        #expect(try PhotoFacts.read(dng).lost(in: result.facts) == [])
        let copy = try ConverterTests.thumbnail(result.url), shown = try EmbeddedPreview.picture(in: dng, side: 512) ?? ConverterTests.thumbnail(dng)
        #expect(ImageCompare.isSame(copy, shown, within: 4))
    }

    /// Newer iPhones may store the finished picture in another format. Without it the copy would get other colours, and no check would tell.
    @Test func isLeftAloneWhenThePictureInsideIsNotAJPEG() async throws {
        var data = try Data(contentsOf: PublicSamples.url("iPhone 12 Pro ProRAW"))
        let tiff = try TIFF(data), start = try tiff.uint32(4)   // the first directory describes the picture
        let entry = try #require(try (0..<40).map { start + 2 + $0 * 12 }.first { try tiff.uint32($0) >> (tiff.bigEndian ? 16 : 0) & 0xFFFF == TIFF.Tag.compression.rawValue })
        data.replaceSubrange(entry + 8 ..< entry + 10, with: tiff.bigEndian ? [0xCD, 0x42] : [0x42, 0xCD])   // 52546, JPEG XL
        let dng = folder.file("changed.dng")
        try data.write(to: dng)
        await #expect(throws: EmbeddedPreview.Failure.unknownFormat) {
            try await Converter.convert(dng: dng, into: folder.url, name: "IMG_1", place: nil)
        }
        #expect(folder.contents == ["changed.dng"])
    }

    static func words(in url: URL) -> [String: [String]] {
        let paths = ["xmp:Label", "xmp:Rating", "dc:title", "dc:creator", "dc:rights", "dc:description", "dc:subject", "lr:hierarchicalSubject", "photoshop:Headline",
                     "photoshop:Credit", "photoshop:Source", "photoshop:City", "photoshop:State", "photoshop:Country",
                     "Iptc4xmpCore:Location", "Iptc4xmpExt:PersonInImage", "xmpRights:UsageTerms"]
        guard let tags = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap({ CGImageSourceCopyMetadataAtIndex($0, 0, nil) }) else { return [:] }
        return paths.reduce(into: [:]) { words, path in
            guard let value = CGImageMetadataCopyTagWithPath(tags, nil, path as CFString).flatMap(CGImageMetadataTagCopyValue) else { return }
            words[path] = (value as? [CGImageMetadataTag])?.compactMap { CGImageMetadataTagCopyValue($0) as? String } ?? ["\(value)"]
        }
    }

    /// The phone makes the finished picture of an edited photo. Even one that says everything about the camera leaves out what the photographer wrote into the RAW file.
    @Test(arguments: [UTType.jpeg, .heic], [false, true]) func aFinishedPictureGetsTheNamesAndWordsFromTheRAWFile(type: UTType, knowsTheCamera: Bool) throws {
        let dng = try PublicSamples.lightroomWithWords(in: folder), written = Self.words(in: dng), facts = try PhotoFacts.read(dng), render = folder.file("render")
        let camera: [CFString: Any] = [kCGImagePropertyExifDictionary: ConverterTests.values(dng, kCGImagePropertyExifDictionary),
                                       kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: facts.make, kCGImagePropertyTIFFModel: facts.model] as [CFString: Any?]]
        let destination = try #require(CGImageDestinationCreateWithURL(render as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, testImage(width: 400, height: 300), (knowsTheCamera ? camera : [:]) as CFDictionary)
        try #require(CGImageDestinationFinalize(destination) && written.count == 17 && Self.words(in: render).isEmpty)
        let result = try Converter.adopt(render: render, dng: dng, into: folder.url, name: "IMG_1", place: nil)
        #expect(Self.words(in: result.url) == written)
    }

    /// Lending the look of a picture this small to the RAW one leaves halos around every edge.
    @Test(arguments: ["iPhone XS ProCamera", "DJI Mini 3", "Pixel 7 Pro"]) func isLeftAloneWhenThePictureInsideIsSmall(name: String) async throws {
        await #expect(throws: Converter.Failure.smallPicture) {
            try await Converter.convert(dng: PublicSamples.url(name), into: folder.url, name: "IMG_1", place: nil)
        }
        #expect(folder.contents == [])
    }
}
