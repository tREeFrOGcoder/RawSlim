import Foundation
import Testing
@testable import RawSlimCore

@Suite struct ChoicesTests {
    @Test func aTrialCoversRareTraits() {
        var traits = Array(repeating: Set(["2024", "unedited"]), count: 500)
        traits[137] = ["2024", "hidden"]; traits[256] = ["2023", "favorite", "album"]; traits[499] = ["2026", "edited"]
        let picked = Choices.trial(count: 20, traits: traits)
        #expect(picked.count == 20 && Set(picked).count == 20)
        #expect(Set([137, 256, 499]).isSubset(of: picked))
    }

    @Test func aTrialSpreadsOverTheWholeLibrary() {
        let picked = Choices.trial(count: 10, traits: Array(repeating: ["same"], count: 1000))
        #expect(picked.contains { $0 < 200 } && picked.contains { $0 > 800 })
    }

    @Test func aSmallLibraryIsTakenWhole() {
        #expect(Set(Choices.trial(count: 20, traits: [["a"], ["b"], ["a"]])) == [0, 1, 2])
        #expect(Choices.trial(count: 20, traits: []) == [])
    }

    func entry(_ id: String, _ state: Journal.State, copy: String? = "copy") -> Journal.Entry {
        var entry = Journal.Entry(originalID: id, copyID: copy, filename: "", state: state, source: nil, originalBytes: 0, copyBytes: 0, problems: [], date: Date(timeIntervalSince1970: 0))
        entry.originalModified = 0
        return entry
    }

    /// Nobody would hear of a photo again that is not waiting, not converted and not among the ones that failed.
    @Test func noPhotoDropsOutOfEveryList() {
        for state in Journal.State.allCases {
            for reason in [nil] + Journal.Reason.allCases {
                for copy in [nil, "copy", "gone"] {
                    for (modified, isRendered) in [(0.0, false), (0, true), (nil, false)] {
                        var entry = entry("1", state, copy: copy)
                        (entry.reason, entry.originalModified) = (reason, modified)
                        let entries = ["1": entry], library: Set = ["1", "copy"]
                        #expect(Choices.nextStep(after: entry, inLibrary: library, isRendered: isRendered) != .nothing
                                || !Choices.converted(entries, inLibrary: library).isEmpty || !Choices.failures(entries, inLibrary: library).isEmpty, "\(entry)")
                    }
                }
            }
        }
    }

    /// The rules of version 1.0 missed some things, such as a missing piece of the picture. Its entries do not say when the original was last changed.
    @Test func whatVersionOneCheckedIsCheckedAgainBeforeAnythingIsDeleted() {
        var old = entry("1", .verified)
        old.originalModified = nil
        #expect(Choices.deletable(["1": old], inLibrary: ["1", "copy"]).isEmpty)
        #expect(Choices.nextStep(after: old, inLibrary: ["1", "copy"]) == .check(copyID: "copy") && Choices.nextStep(after: old, inLibrary: ["1"]) == .convert)
    }

    @Test func onlyCheckedPhotosMayBeDeleted() {
        let entries = ["1": entry("1", .verified), "2": entry("2", .failed), "3": entry("3", .undone), "4": entry("4", .deleted)]
        #expect(Choices.deletable(entries, inLibrary: ["1", "2", "3", "4", "copy"]).map(\.originalID) == ["1"])
    }

    @Test func neverDeletesAnOriginalWhoseCopyIsGone() {
        let entries = ["1": entry("1", .verified, copy: "gone"), "2": entry("2", .verified, copy: nil), "3": entry("3", .verified, copy: "here")]
        #expect(Choices.deletable(entries, inLibrary: ["1", "2", "3", "here"]).map(\.originalID) == ["3"])
    }

    @Test func skipsOriginalsThatAreAlreadyGone() {
        #expect(Choices.deletable(["1": entry("1", .verified)], inLibrary: ["copy"]).isEmpty)
    }

    // After a crash or a pause, every photo must continue where it stopped, and never twice.
    @Test func aNewPhotoIsConverted() {
        #expect(Choices.nextStep(after: nil, inLibrary: []) == .convert)
    }

    @Test func aCopyMadeJustBeforeACrashIsCheckedInsteadOfMadeAgain() {
        #expect(Choices.nextStep(after: entry("1", .created), inLibrary: ["1", "copy"]) == .check(copyID: "copy"))
        #expect(Choices.nextStep(after: entry("1", .created), inLibrary: ["1"]) == .convert)
    }

    @Test func finishedPhotosAreLeftAloneUnlessTheCopyDisappeared() {
        #expect(Choices.nextStep(after: entry("1", .verified), inLibrary: ["1", "copy"]) == .nothing)
        #expect(Choices.nextStep(after: entry("1", .verified), inLibrary: ["1"]) == .convert)
    }

    @Test func aFailedPhotoIsRetriedOnlyOnceItsBadCopyIsGone() {
        #expect(Choices.nextStep(after: entry("1", .failed), inLibrary: ["1", "copy"]) == .nothing)
        #expect(Choices.nextStep(after: entry("1", .failed), inLibrary: ["1"]) == .convert)
        #expect(Choices.nextStep(after: entry("1", .failed, copy: nil), inLibrary: ["1"]) == .convert)
    }

    @Test func aPhotoThatWouldOnlyFailAgainIsLeftAloneUntilItIsEdited() {
        var small = entry("1", .failed, copy: nil)
        small.reason = .smallPicture
        #expect(Choices.nextStep(after: small, inLibrary: ["1"]) == .nothing)
        #expect(Choices.nextStep(after: small, inLibrary: ["1"], isRendered: true) == .convert)
    }

    /// One photo can bring the whole app down. It gets one more try and must not hold up the others after that.
    @Test func aPhotoThatStoppedTheAppTwiceIsLeftAlone() {
        #expect(Choices.nextStep(after: entry("1", .started, copy: nil), inLibrary: ["1"]) == .convert)
        #expect(Choices.stoppedTheApp(entry("1", .started, copy: nil)) && Choices.stoppedTheApp(entry("1", .created)), "it can also end while it checks the copy")
        #expect(!Choices.stoppedTheApp(nil) && !Choices.stoppedTheApp(entry("1", .verified)) && !Choices.stoppedTheApp(entry("1", .failed)))
        var unanswered = entry("1", .created)
        unanswered.reason = .other
        #expect(!Choices.stoppedTheApp(unanswered), "iOS did not answer in time, but the app went on")
        var twice = entry("1", .failed, copy: nil)
        twice.reason = .stoppedTheApp
        #expect(Choices.nextStep(after: twice, inLibrary: ["1"]) == .nothing && Choices.nextStep(after: twice, inLibrary: ["1"], isRendered: true) == .nothing)
        twice.state = .undone
        #expect(Choices.nextStep(after: twice, inLibrary: ["1"]) == .convert, "someone removed its copy to have it made again")
    }

    @Test func onlyCopiesThatAreStillThereCountAsConverted() {
        let entries = ["1": entry("1", .verified, copy: "a"), "2": entry("2", .deleted, copy: "b"), "3": entry("3", .verified, copy: "gone"), "4": entry("4", .failed, copy: "c")]
        #expect(Set(Choices.converted(entries, inLibrary: ["1", "a", "b", "3", "4", "c"]).map(\.originalID)) == ["1", "2"])
    }

    /// Someone may have deleted an original by hand and kept its copy, although that one failed the check.
    @Test func neverRemovesACopyWhoseOriginalIsGone() {
        let entries = ["1": entry("1", .failed, copy: "a"), "2": entry("2", .failed, copy: "b"), "3": entry("3", .verified, copy: "c"), "4": entry("4", .failed, copy: nil)]
        #expect(Choices.badCopies(entries, inLibrary: ["1", "a", "b", "3", "c", "4"]).map(\.originalID) == ["1"])
    }

    @Test func onlyOriginalsThatAreStillThereCountAsFailed() {
        let entries = ["1": entry("1", .failed), "2": entry("2", .failed, copy: nil), "3": entry("3", .failed), "4": entry("4", .verified)]
        #expect(Set(Choices.failures(entries, inLibrary: ["1", "2", "4", "copy"]).map(\.originalID)) == ["1", "2"])
    }

    @Test func anOriginalBroughtBackFromRecentlyDeletedIsNotConvertedAgain() {
        #expect(Choices.nextStep(after: entry("1", .deleted), inLibrary: ["1", "copy"]) == .nothing)
        #expect(Choices.nextStep(after: entry("1", .undone), inLibrary: ["1"]) == .convert)
    }
}
