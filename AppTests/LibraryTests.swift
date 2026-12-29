import CoreLocation
import Photos
import RawSlimCore
import Synchronization
import Testing
import UIKit
import UniformTypeIdentifiers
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

    /// The RAW file still says where it was taken after someone removed the place in Photos, for example because it was at home.
    @Test func aPlaceThatWasRemovedStaysRemoved() async throws {
        let dng = try #require(Library.samples.first { (try? PhotoFacts.read($0).latitude) ?? nil != nil }), id = try await Library.add(dng)
        #expect(Library.asset(id)?.location != nil)
        try await Library.change(id) { $0.location = nil }
        let photo = try #require(scanned(id)), copy = try await store.makeCopy(of: photo) { _, _ in }
        let problems = try await store.check(photo, copyID: copy)
        #expect(problems == [] && Library.asset(id)?.location == nil && Library.asset(copy) != nil && Library.asset(copy)?.location == nil)
    }

    @Test func wordsThatWereRemovedStayRemoved() async throws {
        let id = try await Library.add(try Library.dngWithWords(in: folder)), before = try #require(Library.asset(id)).extendedMetadata
        #expect(before.caption == "Simon Harhues" && before.keywords == ["Simon Harhues"] && Library.asset(id)?.rating == .four)
        try await Library.change(id) { $0.caption = ""; $0.removeKeyword("Simon Harhues"); $0.addKeyword("sea"); $0.rating = .unset }
        let photo = try #require(scanned(id)), copy = try await store.makeCopy(of: photo) { _, _ in }
        let problems = try await store.check(photo, copyID: copy), after = try #require(Library.asset(copy)).extendedMetadata
        #expect(problems == [] && (after.caption ?? "") == "" && after.keywords == ["sea"] && Library.asset(copy)?.rating == .unset)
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
    @Test func nothingThatHasMoreThanAPictureIsTouched() throws {
        func isAlone(_ more: (PHAssetResourceType, UTType)...) -> Bool { PhotoStore.isJustAPicture([(.photo, .dng)] + more) }
        #expect(isAlone() && isAlone((.fullSizePhoto, .heic), (.adjustmentData, .propertyList), (.adjustmentBasePhoto, .jpeg)))
        #expect(!isAlone((.alternatePhoto, .jpeg)) && !isAlone((.pairedVideo, .quickTimeMovie)) && !isAlone((.audio, .wav)) && !isAlone((.audio, .data)))
        // Later versions of iOS can add kinds that this app does not know. Notes about an edit are fine, anything to see or hear is not.
        let new = try #require(PHAssetResourceType(rawValue: 99))
        #expect(isAlone((new, .data)) && !isAlone((new, .heic)) && !isAlone((new, .mpeg4Movie)) && !isAlone((new, .mpeg4Audio)))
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

    /// Everything the app wrote down, oldest first.
    func record() throws -> [Journal.Entry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try Data(contentsOf: folder.appending(path: "journal.jsonl")).split(separator: UInt8(ascii: "\n")).map { try decoder.decode(Journal.Entry.self, from: Data($0)) }
    }

    /// The app can end between making a copy and checking it. What someone does to the original until the next run is not in the copy.
    @Test func aSmallEditBeforeTheCheckIsNoticed() async throws {
        let id = try await Library.add(Library.samples[0]), runner = Runner(folder: folder)
        await runner.open()
        runner.startAll()
        try await finish(runner)
        #expect(runner.deletable.contains { $0.originalID == id })
        // back to the moment when the copy had just been made
        let url = folder.appending(path: "journal.jsonl"), kept = try record().filter { $0.originalID != id || $0.state != .verified }
        #expect(kept.last { $0.originalID == id }?.state == .created)
        try FileManager.default.removeItem(at: url)
        for entry in kept { try Journal(url: url).append(entry) }
        try await Library.paintABar(id)

        let later = Runner(folder: folder)
        await later.open()
        later.startAll()
        try await finish(later)
        #expect(later.entries[id]?.state == .failed && later.entries[id]?.reason == .changed)
        #expect(!later.deletable.contains { $0.originalID == id } && later.badCopies.contains { $0.originalID == id })
    }

    /// Version 1.0 did not write down which version of the original it had copied, only when.
    @Test func recordsOfTheFirstVersionStillTellWhetherAPhotoWasTouched() async throws {
        let id = try await Library.add(Library.samples[0]), changed = try #require(Library.asset(id)?.modificationDate)
        func wasTouched(_ date: Date, _ exact: Double? = nil) throws -> Bool {
            var entry = Journal.Entry(originalID: id, copyID: "", filename: "", state: .created, source: nil, originalBytes: 0, copyBytes: 0, problems: [], date: date)
            entry.originalModified = exact
            return try store.wasTouched(since: entry)
        }
        #expect(try !wasTouched(changed + 1) && wasTouched(changed - 1))
        let exact = changed.timeIntervalSinceReferenceDate
        #expect(try !wasTouched(changed - 1, exact) && wasTouched(changed + 1, exact - 0.001) && wasTouched(changed + 1, exact + 3600), "another device's clock can be ahead")
    }

    /// Version 1.0 let a place that someone had removed come back with the copy.
    @Test func copiesThatVersionOneCheckedAreCheckedAgain() async throws {
        let good = try await Library.add(Library.samples[0]), bad = try await Library.add(Library.samples[0]), first = Runner(folder: folder)
        try await Library.change(bad) { $0.location = nil }
        await first.open()
        first.startAll()
        try await finish(first)
        let copies = first.entries.compactMapValues(\.copyID), url = folder.appending(path: "journal.jsonl")
        try await Library.change(try #require(copies[bad])) { $0.location = CLLocation(latitude: 35, longitude: 139) }
        try FileManager.default.removeItem(at: url)
        for var entry in first.entries.values {   // the way version 1.0 wrote it down
            (entry.originalModified, entry.date) = (nil, .now + 2)
            try Journal(url: url).append(entry)
        }

        let runner = Runner(folder: folder), count = Library.count()
        await runner.open()
        #expect(runner.deletable.isEmpty && runner.waiting.count == runner.photos.count)
        runner.startAll()
        try await finish(runner)
        #expect(runner.failures.map(\.originalID) == [bad] && runner.entries[bad]?.reason == .unlike && runner.entries[bad]?.problems == ["place"])
        #expect(runner.deletable.count == runner.photos.count - 1 && runner.entries[good]?.copyID == copies[good] && Library.count() == count, "no second copies")
        let later = Runner(folder: folder)
        await later.open()
        #expect(later.waiting.isEmpty && later.deletable.count == runner.deletable.count, "once is enough")
    }

    /// One photo can bring the app down, and then the next run would get to it and end again.
    @Test func photosTheAppStoppedAtComeLastAndGetOneMoreTry() async throws {
        var ids: [String] = []
        for _ in 0..<4 { ids.append(try await Library.add(Library.samples[0])) }
        let journal = Journal(url: folder.appending(path: "journal.jsonl"))
        func write(_ id: String, _ state: Journal.State, _ reason: Journal.Reason? = nil) throws {
            var entry = Journal.Entry(originalID: id, copyID: nil, filename: "", state: state, source: nil, originalBytes: 0, copyBytes: 0, problems: [], date: .now)
            entry.reason = reason
            try journal.append(entry)
        }
        for id in ids[0...1] { try write(id, .started) }
        try write(ids[2], .failed, .stoppedTheApp)   // this one had its second chance
        let runner = Runner(folder: folder)
        await runner.open()
        #expect(Set(runner.waiting.suffix(2).map(\.id)) == Set(ids[0...1]) && !runner.waiting.contains { $0.id == ids[2] })
        runner.startAll()
        try await finish(runner)
        #expect(ids.map { runner.entries[$0]?.state } == [.verified, .verified, .failed, .verified] && runner.failures.map(\.originalID) == [ids[2]])

        let lines = try record(), first = try #require(lines.dropFirst(3).firstIndex { ids[0...1].contains($0.originalID) })
        #expect(lines.prefix(first).last { $0.originalID == ids[3] }?.state == .verified, "the others are finished first")
        #expect(lines[3...].contains { $0.originalID == ids[3] && $0.state == .started }, "written down before the work begins")
        // One at a time, and marked as failed in advance in case the app ends again.
        #expect(lines[first...].map(\.state) == [.failed, .created, .verified, .failed, .created, .verified])

        // Something else may have ended the app, so there has to be a way back.
        runner.tryAgain()
        try await finish(runner)
        #expect(runner.entries[ids[2]]?.state == .verified && runner.failures.isEmpty)
        #expect(try record()[lines.count...].map(\.state) == [.failed, .created, .verified])
    }

    /// iOS pauses apps in the background, and then an answer can come too late although the copy is fine.
    @Test func aCopyIsNotCalledBadBecauseTheAnswerTookTooLong() {
        var entry = Journal.Entry(originalID: "a", copyID: "b", filename: "", state: .started, source: nil, originalBytes: 0, copyBytes: 0, problems: [], date: .now)
        #expect(Runner.entry(entry, after: Answer.TimedOut()).state == .created && Runner.entry(entry, after: PhotoStore.Failure.missing).state == .failed)
        // On its second chance a photo is marked as failed in advance. That must not stick to it, or it would never be mentioned again.
        (entry.state, entry.reason) = (.failed, .stoppedTheApp)
        let late = Runner.entry(entry, after: Answer.TimedOut())
        #expect(Choices.nextStep(after: late, inLibrary: ["a", "b"]) == .check(copyID: "b") && !Choices.stoppedTheApp(late), "the app did not end")
        entry.copyID = nil
        #expect(Runner.entry(entry, after: Answer.TimedOut()).state == .failed && Runner.entry(entry, after: Answer.TimedOut()).reason == .other)
    }

    @Test func aPausedRunFinishesWhatItStartedAndGoesOnLater() async throws {
        for _ in 0..<9 { _ = try await Library.add(Library.samples[0]) }
        let runner = Runner(folder: folder), count = Library.count()
        await runner.open()
        runner.startAll()
        while runner.queueDone == 0 { try await Task.sleep(for: .milliseconds(20)) }
        runner.pause()
        try await finish(runner)
        #expect(!runner.waiting.isEmpty && !runner.deletable.isEmpty && runner.failures.isEmpty)
        #expect(runner.entries.values.allSatisfy { $0.state == .verified }, "nothing is left half done")
        runner.startAll()
        try await finish(runner)
        #expect(runner.waiting.isEmpty && Library.count() == count + runner.photos.count, "one copy each")
    }

    @Test func photosTakenMeanwhileAreFoundOnComingBack() async throws {
        let first = try await Library.add(Library.samples[0]), runner = Runner(folder: folder)
        await runner.open()
        let second = try await Library.add(Library.samples[1])
        await runner.lookAgain()
        #expect(runner.phase == .ready && Set(runner.photos.map(\.id)).isSuperset(of: [first, second]))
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

    /// Coming back makes the app look for new photos, and that may be the moment when someone starts a run.
    @Test func aRunThatStartsWhileTheAppOpensAgainIsLeftAlone() async throws {
        for _ in 0..<4 { _ = try await Library.add(Library.samples[0]) }
        let runner = Runner(folder: folder), count = Library.count()
        await runner.open()
        let opening = Task { await runner.open() }
        await Task.yield()
        runner.startAll()
        #expect(runner.phase == .converting)
        await opening.value
        #expect(runner.phase == .converting && UIApplication.shared.isIdleTimerDisabled)
        try await finish(runner)
        #expect(runner.waiting.isEmpty && Library.count() == count + runner.photos.count, "one copy each")
    }

    /// Makes a copy the way a run does, up to the point where it would be checked.
    func copyButDoNotCheck(_ photo: RAWPhoto) async throws -> String {
        let journal = Journal(url: folder.appending(path: "journal.jsonl")), lastChange = try store.lastChange(of: photo.id)
        return try await store.makeCopy(of: photo) { copyID, conversion in
            var entry = Journal.Entry(originalID: photo.id, copyID: copyID, filename: photo.filename, state: .created, source: conversion.source.rawValue,
                                      originalBytes: photo.bytes, copyBytes: conversion.bytes, problems: [], date: .now)
            entry.originalModified = lastChange
            try? journal.append(entry)
        }
    }

    /// Until the app goes on, someone may already be writing on the copy. It looks just like the original.
    @Test func whatSomeoneWroteOnACopyIsNotOverwritten() async throws {
        let id = try await Library.add(Library.samples[0]), copy = try await copyButDoNotCheck(try #require(scanned(id)))
        try await Library.change(copy) { $0.caption = "beach"; $0.addKeyword("sea") }
        let runner = Runner(folder: folder)
        await runner.open()
        runner.startAll()
        try await finish(runner)
        #expect(runner.entries[id]?.state == .failed && runner.entries[id]?.reason == .unlike && runner.entries[id]?.problems == ["caption", "keywords"])
        #expect(Library.asset(copy)?.extendedMetadata.caption == "beach" && Library.asset(copy)?.extendedMetadata.keywords == ["sea"])
    }

    @Test func aCopyMadeJustBeforeACrashIsCheckedAndNotMadeAgain() async throws {
        let id = try await Library.add(Library.samples[0]), copy = try await copyButDoNotCheck(try #require(scanned(id)))
        let runner = Runner(folder: folder)
        await runner.open()
        #expect(runner.waiting.contains { $0.id == id } && !runner.deletable.contains { $0.originalID == id })
        runner.startAll()
        try await finish(runner)
        #expect(runner.entries[id]?.state == .verified && runner.entries[id]?.copyID == copy)
        #expect(try record().filter { $0.originalID == id }.map(\.state) == [.created, .failed, .verified], "marked as failed in advance in case the app ends again")
    }

    @Test func aTrialWithoutEnoughSpaceDoesNotSayDone() async throws {
        _ = try await Library.add(Library.samples[0])
        let runner = Runner(folder: folder, minimumFreeSpace: .max)
        await runner.open()
        runner.startTrial()
        try await finish(runner)
        #expect(runner.notice == .lowSpace && runner.entries.isEmpty)
    }

    @Test func aTrialSaysHowManyPhotosWereConverted() async throws {
        let small = try await Library.add(Library.publicSample("DJI Mini 3"))   // has only a small picture inside
        _ = try await Library.add(Library.samples[0])
        let runner = Runner(folder: folder)
        await runner.open()
        runner.startTrial()
        try await finish(runner)
        let good = runner.deletable.count
        #expect(runner.entries[small]?.reason == .smallPicture && good > 0)
        #expect(runner.notice == .trialReady(good, of: runner.queueTotal) && good < runner.queueTotal)
        #expect(!Library.contents(ofAlbum: try trialAlbum()).contains(small))
        // An edit gives it a finished picture. Then it can be converted, and it is no longer in the way of the other tests.
        try await Library.cropToLeftHalf(small)
        await runner.open()
        runner.startAll()
        try await finish(runner)
        #expect(runner.entries[small]?.state == .verified && runner.failures.isEmpty)
    }

    func trialAlbum() throws -> String {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", Runner.trialAlbum)
        return try #require(PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject).localIdentifier
    }

    @Test func theTrialPutsEachCopyRightAfterItsOriginal() async throws {
        let id = try await Library.add(Library.samples[0]), runner = Runner(folder: folder)
        await runner.open()
        runner.startTrial()
        try await finish(runner)
        let shown = Library.contents(ofAlbum: try trialAlbum())
        for (original, copy) in runner.entries.values.compactMap({ entry in entry.copyID.map { (entry.originalID, $0) } }) {
            guard let place = shown.firstIndex(of: original) else { continue }   // hidden photos do not show in albums
            #expect(shown.indices.contains(place + 1) && shown[place + 1] == copy)
        }
        #expect(!runner.entries.isEmpty && (runner.photos.count > 20 || runner.entries[id] != nil))
        await runner.setAsideChanged()
        #expect(runner.badCopies.isEmpty && !runner.deletable.isEmpty, "being in the trial album is no change")
    }
}
