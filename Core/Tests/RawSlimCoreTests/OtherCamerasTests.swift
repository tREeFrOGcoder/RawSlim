import CoreGraphics
import Foundation
import Testing
@testable import RawSlimCore

/// DNGs from other phones, cameras and apps. They are in the public domain, and tools/get_samples.sh downloads them.
enum PublicSamples {
    static let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Samples").standardized
    static var available: Bool { FileManager.default.fileExists(atPath: url("iPhone 12 Pro ProRAW").path) }
    static func url(_ name: String) -> URL { folder.appending(path: name + ".dng") }
}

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

    /// Lending the look of a picture this small to the RAW one leaves halos around every edge.
    @Test(arguments: ["iPhone XS ProCamera", "DJI Mini 3", "Pixel 7 Pro"]) func isLeftAloneWhenThePictureInsideIsSmall(name: String) async throws {
        await #expect(throws: Converter.Failure.smallPicture) {
            try await Converter.convert(dng: PublicSamples.url(name), into: folder.url, name: "IMG_1", place: nil)
        }
        #expect(folder.contents == [])
    }
}
