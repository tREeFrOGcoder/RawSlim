import CoreGraphics
import Foundation
import Testing
@testable import RawSlimCore

@Suite struct JournalTests {
    let folder = TemporaryFolder()

    func entry(_ id: String, _ state: Journal.State = .verified) -> Journal.Entry {
        .init(originalID: id, copyID: "copy-\(id)", filename: "IMG_\(id).DNG", state: state, source: "embeddedJPEG",
              originalBytes: 50_000_000, copyBytes: 5_000_000, problems: [], date: Date(timeIntervalSince1970: 1_790_000_000))
    }

    @Test func startsEmpty() throws { #expect(try Journal(url: folder.file("none.jsonl")).load().isEmpty) }

    @Test func remembersEntriesAcrossRuns() throws {
        let url = folder.file("j.jsonl")
        try Journal(url: url).append(entry("1")); try Journal(url: url).append(entry("2", .failed))
        #expect(try Journal(url: url).load() == ["1": entry("1"), "2": entry("2", .failed)])
    }

    @Test func theLatestStateWins() throws {
        let journal = Journal(url: folder.file("j.jsonl"))
        try journal.append(entry("1")); try journal.append(entry("1", .deleted))
        #expect(try journal.load()["1"]?.state == .deleted)
    }

    @Test func photosFinishingAtTheSameTimeAreAllRecorded() async throws {
        let journal = Journal(url: folder.file("j.jsonl")), entries = (0..<300).map { entry("\($0)") }
        await withTaskGroup(of: Void.self) { group in
            for entry in entries { group.addTask { try? journal.append(entry) } }
        }
        #expect(try journal.load().count == 300)
    }

    /// Version 0.1 did not write down why a photo failed.
    @Test func remembersWhyAPhotoFailedAndReadsOlderLines() throws {
        let journal = Journal(url: folder.file("journal.jsonl"))
        try Data(#"{"copyBytes":0,"copyID":"c","date":"2026-12-28T00:00:00Z","filename":"A.DNG","originalBytes":1,"originalID":"a","problems":["picture"],"state":"failed"}"#.utf8).write(to: journal.url)
        var entry = entry("b", .failed)
        entry.reason = .inCloud
        try journal.append(entry)
        let entries = try journal.load()
        #expect(entries["a"]?.problems == ["picture"] && entries["a"]?.reason == nil && entries["b"]?.reason == .inCloud)
    }

    @Test func survivesACrashInTheMiddleOfALine() throws {
        let url = folder.file("j.jsonl"), journal = Journal(url: url)
        try journal.append(entry("1")); try journal.append(entry("2"))
        let whole = try Data(contentsOf: url); try whole.prefix(whole.count - 30).write(to: url)
        #expect(try journal.load() == ["1": entry("1")])
        try journal.append(entry("3"))
        #expect(try journal.load() == ["1": entry("1"), "3": entry("3")])
    }
}

@Suite struct ImageCompareTests {
    @Test func theSamePictureIsZero() throws {
        let image = testImage(width: 400, height: 300)
        #expect(try #require(ImageCompare.meanDifference(image, image)) < 0.01)
    }

    @Test func aSmallerCopyIsStillTheSamePicture() throws {
        let difference = try #require(ImageCompare.meanDifference(testImage(width: 1600, height: 1200), testImage(width: 400, height: 300)))
        #expect(difference < 3)
    }

    @Test func aDifferentPictureStandsOut() throws {
        let difference = try #require(ImageCompare.meanDifference(testImage(width: 400, height: 300), testImage(width: 400, height: 300, flipped: true)))
        #expect(difference > 30)
    }

    @Test func aBlackPictureStandsOut() throws {
        let black = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        #expect(try #require(ImageCompare.meanDifference(testImage(width: 400, height: 300), black)) > 30)
    }

    @Test func theLimitDecidesWhatCountsAsTheSamePicture() throws {
        let image = testImage(width: 400, height: 300), other = testImage(width: 400, height: 300, flipped: true)
        let apart = try #require(ImageCompare.meanDifference(image, other))
        #expect(ImageCompare.isSame(image, image) && !ImageCompare.isSame(image, other))
        #expect(ImageCompare.isSame(image, other, within: apart + 0.1) && !ImageCompare.isSame(image, other, within: apart - 0.1))
        #expect(!ImageCompare.isSame(image, testImage(width: 300, height: 300), within: 255))
    }

    @Test func aDifferentShapeCannotMatch() {
        let square = testImage(width: 300, height: 300)
        #expect(ImageCompare.meanDifference(testImage(width: 400, height: 300), square) == nil)
        #expect(ImageCompare.meanDifference(square, square) != nil)
    }
}
