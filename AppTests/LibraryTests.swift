import CoreLocation
import Photos
import RawSlimCore
import Synchronization
import Testing
import UIKit
@testable import RawSlim

@Suite(.serialized, .enabled(if: Library.samples.count >= 3, "needs three DNGs in RAWSLIM_SAMPLES")) @MainActor
struct LibraryTests {
    let folder: URL
    let store: PhotoStore

    init() throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = PhotoStore(workFolder: folder.appending(path: "work"))
    }

    func scanned(_ id: String) -> RAWPhoto? { store.scan { _, _ in }.first { $0.id == id } }

    @Test func aCopyKeepsEveryLabelAndItsPlaceInEveryAlbum() async throws {
        let before = try await Library.add(Library.samples[0]), after = try await Library.add(Library.samples[1])
        // Time, time zone and place were all corrected by hand, so they differ from what the file says.
        let id = try await Library.add(Library.samples[2]) { request in
            request.isFavorite = true
            request.creationDate = Date(timeIntervalSince1970: 1_700_000_000.25)
            request.timeZone = TimeZone(identifier: "Asia/Tokyo")
            request.location = CLLocation(latitude: 35.0123, longitude: 139.0456)
            request.caption = "beach"
            request.addKeyword("sea")
            request.rating = .four
        }
        let album = try await Library.makeAlbum("Trip", with: [before, id, after]), other = try await Library.makeAlbum("Best", with: [id])

        let photo = try #require(scanned(id))
        #expect(photo.facts.isFavorite && photo.facts.albums == [album, other] && photo.facts.utcOffset == 9 * 3600)
        #expect(photo.facts.caption == "beach" && photo.facts.keywords == ["sea"] && photo.facts.rating == 4 && photo.bytes > 1_000_000)
        let copy = try await store.makeCopy(of: photo) { _, _ in }
        let problems = try await store.check(photo, copyID: copy)
        #expect(problems == [])
        #expect(Library.contents(ofAlbum: album) == [before, id, copy, after] && Library.contents(ofAlbum: other) == [id, copy])

        let result = try #require(Library.asset(copy))
        #expect(result.creationDate == Date(timeIntervalSince1970: 1_700_000_000.25) && result.isFavorite && !result.isHidden)
        #expect(result.extendedMetadata.timeZone?.secondsFromGMT(for: result.creationDate!) == 9 * 3600)
        let stem = (photo.filename as NSString).deletingPathExtension
        #expect(["\(stem).JPG", "\(stem).HEIC"].contains(Library.filename(copy)))
    }

    /// Nobody corrected this one: time, time zone and place have to come out of the new file by themselves.
    @Test(arguments: Library.samples) func anUntouchedPhotoNeedsNoRepair(dng: URL) async throws {
        let id = try await Library.add(dng), photo = try #require(scanned(id))
        let copy = try await store.makeCopy(of: photo) { _, _ in }
        let original = try #require(Library.asset(id)), result = try #require(Library.asset(copy))
        #expect(try abs(#require(result.creationDate).timeIntervalSince(#require(original.creationDate))) < 0.01)
        #expect(result.extendedMetadata.timeZone?.secondsFromGMT(for: result.creationDate!) == photo.facts.utcOffset && photo.facts.utcOffset != nil)
        #expect((result.location == nil) == (original.location == nil))
        let problems = try await store.check(photo, copyID: copy)
        #expect(problems == [])
    }

    @Test func aHiddenPhotoIsFoundAndStaysHidden() async throws {
        let id = try await Library.add(Library.samples[0]) { $0.isHidden = true }, photo = try #require(scanned(id))
        let album = try await Library.makeAlbum("Private", with: [id])
        #expect(photo.facts.isHidden)
        let copy = try await store.makeCopy(of: photo) { _, _ in }
        #expect(Library.asset(copy)?.isHidden == true && Library.contents(ofAlbum: album, hidden: true) == [id, copy])
        let problems = try await store.check(photo, copyID: copy)
        #expect(problems == [])
    }

    @Test func anEditedPhotoKeepsItsEdit() async throws {
        let id = try await Library.add(Library.samples[0]), whole = try #require(Library.asset(id)).pixelWidth
        try await Library.cropToLeftHalf(id)
        let photo = try #require(scanned(id))
        #expect(photo.traits.contains("rendered") && photo.facts.pixelWidth <= whole / 2)   // less if the editor got a smaller preview
        let source = Mutex<PixelSource?>(nil)
        let copy = try await store.makeCopy(of: photo) { _, conversion in source.withLock { $0 = conversion.source } }
        #expect(source.withLock { $0 } == .phoneRender && Library.asset(copy)?.pixelWidth == photo.facts.pixelWidth)
        let problems = try await store.check(photo, copyID: copy)
        #expect(problems == [])
    }

    /// The scan can be hours old by the time a photo's turn comes.
    @Test func aLabelAddedAfterTheScanReachesTheCopy() async throws {
        let id = try await Library.add(Library.samples[0]), photo = try #require(scanned(id))
        try await Library.change(id) { $0.isFavorite = true }
        let album = try await Library.makeAlbum("Late", with: [id])
        let copy = try await store.makeCopy(of: photo) { _, _ in }
        #expect(Library.asset(copy)?.isFavorite == true && Library.contents(ofAlbum: album) == [id, copy])
        let problems = try await store.check(photo, copyID: copy)
        #expect(problems == [])
    }

    @Test func theJournalCanBeCopiedToAMac() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "UIFileSharingEnabled") as? Bool == true)
    }

    @Test func aWrongPictureDoesNotPassTheCheck() async throws {
        let id = try await Library.add(Library.samples[0]), photo = try #require(scanned(id))
        let wrong = try await Library.add(Library.jpeg(in: folder))
        #expect(try await store.check(photo, copyID: wrong).contains("picture"))
    }

    /// The camera's picture may only speak for a photo nobody edited, or an edit could get lost without anyone noticing.
    @Test func aCopyWithoutTheEditDoesNotPassTheCheck() async throws {
        let id = try await Library.add(Library.samples[0]), photo = try #require(scanned(id))
        let copy = try await store.makeCopy(of: photo) { _, _ in }
        #expect(try await store.check(photo, copyID: copy) == [])
        try await Library.invertColours(id)
        #expect(try await store.check(photo, copyID: copy).contains("picture"))
    }

    /// On a phone the library can show an untouched RAW photo much duller than the camera did, so there has to be a second opinion.
    @Test(arguments: Library.samples) func theCameraPictureIsFoundAndUpright(dng: URL) async throws {
        let id = try await Library.add(dng), photo = try #require(scanned(id)), asset = try #require(Library.asset(id))
        let camera = try #require(try await store.cameraPicture(of: asset))
        let copy = try #require(Library.asset(try await store.makeCopy(of: photo) { _, _ in }))
        #expect((camera.width > camera.height) == (copy.pixelWidth > copy.pixelHeight) && max(camera.width, camera.height) == 512)
        #expect(ImageCompare.isSame(camera, try await store.picture(of: copy), within: 4))
    }

    /// A pair already has a finished picture, whichever of the two is the original, and deleting it would take that picture along.
    @Test func onlyPhotosThatAreJustADNGAreListed() async throws {
        let picture = try await Library.add(Library.jpeg(in: folder)), dng = Library.samples[0]
        let pair = try await Library.add(Library.jpeg(in: folder), alternate: dng), reversed = try await Library.add(dng, alternate: Library.jpeg(in: folder))
        let other = folder.appending(path: "DSC00001.ARW")   // a camera's own RAW format
        try FileManager.default.copyItem(at: dng, to: other)
        let camera = try await Library.add(other), listed = try await Library.add(dng)
        #expect(Set(store.scan { _, _ in }.map(\.id)).intersection([picture, pair, reversed, camera, listed]) == [listed])
    }

    /// Looking only through the album of RAW photos is much faster, but it has to find the same ones.
    /// The simulator cannot make a RAW Live Photo, so this looks at the rule alone.
    @Test func nothingThatHasMoreThanAPictureIsTouched() {
        #expect(PhotoStore.isJustAPicture([.photo]) && PhotoStore.isJustAPicture([.photo, .fullSizePhoto, .adjustmentData, .adjustmentBasePhoto]))
        #expect(!PhotoStore.isJustAPicture([.photo, .alternatePhoto]) && !PhotoStore.isJustAPicture([.photo, .pairedVideo]) && !PhotoStore.isJustAPicture([.photo, .audio]))
    }

    @Test func theScanMissesNothing() async throws {
        let plain = try await Library.add(Library.samples[0]), hidden = try await Library.add(Library.samples[1]) { $0.isHidden = true }
        let edited = try await Library.add(Library.samples[2])
        try await Library.cropToLeftHalf(edited)
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        var all: Set<String> = []
        PHAsset.fetchAssets(with: .image, options: options).enumerateObjects { asset, _, _ in
            let resources = PHAssetResource.assetResources(for: asset)
            if resources.contains(where: { $0.type == .photo && $0.contentType.conforms(to: .dng) }), !resources.contains(where: { $0.type == .alternatePhoto }) { all.insert(asset.localIdentifier) }
        }
        #expect(all.isSuperset(of: [plain, hidden, edited]) && Set(store.scan { _, _ in }.map(\.id)) == all)
    }

    /// The numbers behind "failed" mean nothing to a person. These three are worth telling apart, because each needs something else.
    @Test func aFailureIsPutDownToItsReason() {
        #expect(PhotoStore.reason(for: PHPhotosError(.networkAccessRequired)) == .inCloud)
        #expect(PhotoStore.reason(for: Converter.Failure.smallPicture) == .smallPicture)
        #expect(PhotoStore.reason(for: Converter.Failure.unreadable) == .other && PhotoStore.reason(for: PHPhotosError(.invalidResource)) == .other)
    }

    // MARK: - The whole run

    func finish(_ runner: Runner) async throws {
        while runner.phase != .ready { try await Task.sleep(for: .milliseconds(100)) }
    }

    @Test func aRunConvertsEverythingOnceAndRemembersIt() async throws {
        _ = try await Library.add(Library.samples[0])
        let runner = Runner(folder: folder)
        await runner.open()
        #expect(runner.phase == .ready && runner.waiting.count == runner.photos.count && runner.deletable.isEmpty)
        runner.startAll()
        try await finish(runner)
        #expect(runner.waiting.isEmpty && runner.failures.isEmpty && runner.deletable.count == runner.photos.count)

        let count = PHAsset.fetchAssets(with: .image, options: nil).count, later = Runner(folder: folder)
        await later.open()
        #expect(later.waiting.isEmpty && later.deletable.count == later.photos.count)
        later.startAll()
        try await finish(later)
        #expect(PHAsset.fetchAssets(with: .image, options: nil).count == count)
    }

    /// Whatever was done to an original after it was converted would be deleted with it.
    @Test func anOriginalThatChangedAfterItWasConvertedIsKept() async throws {
        var ids: [String] = []
        for _ in 0..<5 { ids.append(try await Library.add(Library.samples[0])) }
        _ = try await Library.makeAlbum("Before", with: [ids[4]])
        let runner = Runner(folder: folder)
        await runner.open()
        runner.startAll()
        try await finish(runner)
        try await Task.sleep(for: .seconds(2))   // the journal keeps whole seconds
        try await Library.change(ids[0]) { $0.isFavorite = true }
        _ = try await Library.makeAlbum("Later", with: [ids[1]])
        try await Library.cropToLeftHalf(ids[2])
        // Labels on the copy are safe: it stays.
        let liked = try #require(runner.entries[ids[3]]?.copyID)
        try await Library.change(liked) { $0.isFavorite = true }

        let later = Runner(folder: folder)
        await later.open()
        await later.setAsideChanged()
        let deletable = Set(later.deletable.map(\.originalID))
        #expect(deletable.isDisjoint(with: ids[0...2]) && deletable.isSuperset(of: ids[3...4]))
        #expect(Set(later.badCopies.map(\.originalID)) == Set(ids[0...2]))
        let remembered = try Journal(url: folder.appending(path: "journal.jsonl")).load()
        #expect(remembered[ids[0]]?.state == .failed && remembered[ids[4]]?.state == .verified)
        #expect(remembered[ids[0]]?.reason == .changed && remembered[ids[4]]?.reason == nil)
    }

    /// iOS pauses the app when the screen locks, and looking through a large library takes a while.
    @Test func theScreenStaysOnWhileLookingForPhotos() async throws {
        _ = try await Library.add(Library.samples[0])
        UIApplication.shared.isIdleTimerDisabled = false
        let runner = Runner(folder: folder), opening = Task { await runner.open() }
        var stayedOn = false
        while runner.phase == .scanning {
            stayedOn = stayedOn || UIApplication.shared.isIdleTimerDisabled
            await Task.yield()
        }
        await opening.value
        #expect(stayedOn && !UIApplication.shared.isIdleTimerDisabled)
    }

    @Test func openingAgainLeavesARunAloneAndCleansUpAfterACrash() async throws {
        _ = try await Library.add(Library.samples[0])
        let leftover = URL.temporaryDirectory.appending(path: "work/crashed/original.dng")
        try FileManager.default.createDirectory(at: leftover.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: leftover)
        let runner = Runner(folder: folder)
        await runner.open()
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        runner.startAll()
        await runner.open()
        #expect(runner.phase == .converting)
        try await finish(runner)
        #expect(runner.failures.isEmpty && runner.waiting.isEmpty)
    }

    @Test func aCopyMadeJustBeforeACrashIsCheckedAndNotMadeAgain() async throws {
        let id = try await Library.add(Library.samples[0]), photo = try #require(scanned(id))
        let journal = Journal(url: folder.appending(path: "journal.jsonl"))
        let copy = try await store.makeCopy(of: photo) { copyID, conversion in
            try? journal.append(.init(originalID: id, copyID: copyID, filename: photo.filename, state: .created, source: conversion.source.rawValue,
                                      originalBytes: photo.bytes, copyBytes: conversion.bytes, problems: [], date: .now))
        }
        let runner = Runner(folder: folder)
        await runner.open()
        #expect(runner.waiting.contains { $0.id == id } && !runner.deletable.contains { $0.originalID == id })
        runner.startAll()
        try await finish(runner)
        #expect(runner.entries[id]?.state == .verified && runner.entries[id]?.copyID == copy)
    }

    @Test func theTrialPutsEachCopyRightAfterItsOriginal() async throws {
        let id = try await Library.add(Library.samples[0]), runner = Runner(folder: folder)
        await runner.open()
        runner.startTrial()
        try await finish(runner)
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", Runner.trialAlbum)
        let album = try #require(PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject)
        let shown = Library.contents(ofAlbum: album.localIdentifier)
        for (original, copy) in runner.entries.values.compactMap({ entry in entry.copyID.map { (entry.originalID, $0) } }) {
            guard let place = shown.firstIndex(of: original) else { continue }   // hidden photos do not show in albums
            #expect(shown.indices.contains(place + 1) && shown[place + 1] == copy)
        }
        #expect(!runner.entries.isEmpty && (runner.photos.count > 20 || runner.entries[id] != nil))
        await runner.setAsideChanged()
        #expect(runner.badCopies.isEmpty && !runner.deletable.isEmpty, "being in the trial album is no change")
    }
}
