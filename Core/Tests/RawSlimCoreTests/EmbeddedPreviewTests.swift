import CoreImage
import Foundation
import Testing
@testable import RawSlimCore

@Suite struct EmbeddedPreviewTests {
    let folder = TemporaryFolder()

    func write(_ data: Data) throws -> URL {
        let url = folder.file("\(UUID().uuidString).dng"); try data.write(to: url); return url
    }

    @Test(arguments: [false, true]) func returnsThePreviewByteForByte(bigEndian: Bool) throws {
        let jpeg = jpegData(testImage(width: 400, height: 300))
        let url = try write(FakeDNG(main: .init(width: 400, height: 300, payload: jpeg), bigEndian: bigEndian).data())
        let preview = try #require(try EmbeddedPreview.largest(in: url))
        #expect(preview.jpeg == jpeg)
        #expect(preview.width == 400 && preview.height == 300)
    }

    @Test func picksTheLargestPreview() throws {
        let large = jpegData(testImage(width: 800, height: 600))
        let url = try write(FakeDNG(main: .init(width: 160, height: 120, payload: jpegData(testImage(width: 160, height: 120))),
                                    children: [.init(width: 800, height: 600, payload: large),
                                               .init(width: 320, height: 240, payload: jpegData(testImage(width: 320, height: 240)))]).data())
        #expect(try EmbeddedPreview.largest(in: url)?.jpeg == large)
    }

    @Test func neverMistakesRawDataOrMasksForAPicture() throws {
        let url = try write(FakeDNG(main: .init(width: 256, height: 192, compression: 1, photometric: 2, payload: Data(count: 64)),
                                    children: [.init(width: 4032, height: 3024, photometric: 34892, payload: Data(count: 64)),
                                               .init(width: 2016, height: 1512, photometric: 52527, payload: Data(count: 64))]).data())
        #expect(try EmbeddedPreview.largest(in: url) == nil)
        // the same layout with a real preview must be found, or the check above proves nothing
        let jpeg = jpegData(testImage(width: 256, height: 192))
        let control = try write(FakeDNG(main: .init(width: 256, height: 192, payload: jpeg),
                                        children: [.init(width: 4032, height: 3024, photometric: 34892, payload: Data(count: 64))]).data())
        #expect(try EmbeddedPreview.largest(in: control)?.jpeg == jpeg)
    }

    /// 3, 6 and 8 are photos taken with the phone upside down or upright. The camera stores them the way the sensor saw them.
    @Test(arguments: [nil, 1, 3, 6, 8] as [Int?]) func theCameraPictureComesOutUpright(orientation: Int?) throws {
        let wanted = orientation ?? 1 < 5 ? testImage(width: 800, height: 600) : testImage(width: 600, height: 800)
        let back: CGImagePropertyOrientation = [3: .down, 6: .left, 8: .right][orientation ?? 1] ?? .up
        let turned = CIImage(cgImage: wanted).oriented(back), sensor = try #require(CIContext().createCGImage(turned, from: turned.extent))
        if back != .up { #expect(ImageCompare.meanDifference(sensor, wanted) ?? 99 > 30) }   // turning it makes a difference at all
        let url = try write(FakeDNG(main: .init(width: sensor.width, height: sensor.height, payload: jpegData(sensor)), orientation: orientation).data())
        let picture = try #require(try EmbeddedPreview.picture(in: url, side: 512))
        #expect(max(picture.width, picture.height) == 512)
        #expect(ImageCompare.isSame(picture, wanted, within: 3))
    }

    @Test func aFileWithoutAPreviewHasNoCameraPicture() throws {
        let url = try write(FakeDNG(main: .init(width: 4032, height: 3024, photometric: 34892, payload: Data(count: 64))).data())
        #expect(try EmbeddedPreview.picture(in: url, side: 512) == nil)
    }

    @Test func refusesFilesThatAreNotDNG() throws {
        let url = try write(jpegData(testImage(width: 64, height: 48)))
        #expect(throws: EmbeddedPreview.Failure.notTIFF) { try EmbeddedPreview.largest(in: url) }
    }

    @Test func reportsAFileCutShort() throws {
        let whole = FakeDNG(main: .init(width: 400, height: 300, payload: jpegData(testImage(width: 400, height: 300)))).data()
        for length in [6, 20, whole.count / 2, whole.count - 1] {
            let url = try write(whole.prefix(length))
            #expect(throws: EmbeddedPreview.Failure.truncated, "cut at \(length)") { try EmbeddedPreview.largest(in: url) }
        }
    }

    @Test(.enabled(if: Samples.available), arguments: Samples.all) func realPreviewsDecodeAtTheSizeTheyClaim(dng: URL) throws {
        let preview = try #require(try EmbeddedPreview.largest(in: dng))
        let image = try #require(decode(preview.jpeg))
        #expect(image.width == preview.width && image.height == preview.height)
    }
}
