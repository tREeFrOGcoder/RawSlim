import Foundation
import Observation
import os
import Photos
import RawSlimCore
import UIKit

/// Works through the library and keeps the screen up to date.
@MainActor @Observable
final class Runner {
    enum Phase { case needsAccess, scanning, ready, converting, deleting }
    enum Notice: Equatable { case lowSpace, trialReady(Int, of: Int), deleted(Int), failed(String) }

    static let trialAlbum = "RawSlim Trial"

    private(set) var phase = Phase.scanning
    private(set) var scanned = 0
    private(set) var scanTotal = 0
    private(set) var photos: [RAWPhoto] = []
    private(set) var entries: [String: Journal.Entry] = [:]
    private(set) var queueDone = 0
    private(set) var queueTotal = 0
    private(set) var notice: Notice?

    private var library: Set<String> = []
    private var isOpening = false
    private var job: Task<Void, Never>?
    private let store = PhotoStore(workFolder: URL.temporaryDirectory.appending(path: "work"))
    private let journal: Journal
    private let minimumFreeSpace: Int64

    /// The journal lives in `folder`; in Documents it can be read from a Mac.
    init(folder: URL = .documentsDirectory, minimumFreeSpace: Int64 = 1_500_000_000) {
        journal = Journal(url: folder.appending(path: "journal.jsonl"))
        self.minimumFreeSpace = minimumFreeSpace
    }

    /// Photos that still need work. The ones the app stopped at come last.
    var waiting: [RAWPhoto] {
        let open = photos.filter { nextStep(for: $0) != .nothing }
        return open.filter { !Choices.stoppedTheApp(entries[$0.id]) } + open.filter { Choices.stoppedTheApp(entries[$0.id]) }
    }
    var converted: [Journal.Entry] { Choices.converted(entries, inLibrary: library) }
    var deletable: [Journal.Entry] { Choices.deletable(entries, inLibrary: library) }
    var failures: [Journal.Entry] { Choices.failures(entries, inLibrary: library) }
    var badCopies: [Journal.Entry] { Choices.badCopies(entries, inLibrary: library) }
    /// iOS keeps hidden photos from every app while the Hidden album is locked, so finding none may just mean that it is.
    var foundHiddenPhotos: Bool { photos.contains { $0.facts.isHidden } }

    func open() async {
        guard phase != .converting, phase != .deleting, !isOpening else { return }   // the system may bring the window back during a run
        isOpening = true
        defer { isOpening = false }
        try? FileManager.default.removeItem(at: store.workFolder)   // left over from a crash
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard phase != .converting, phase != .deleting else { return }   // someone was quicker and started a run
        guard access == .authorized else { phase = .needsAccess; return }
        phase = .scanning
        UIApplication.shared.isIdleTimerDisabled = true   // iOS pauses the app when the screen locks
        defer { UIApplication.shared.isIdleTimerDisabled = false }
        let store = store, start = ContinuousClock.now
        let (steps, report) = AsyncStream.makeStream(of: (Int, Int).self, bufferingPolicy: .bufferingNewest(1))
        let scan = Task.detached(priority: .userInitiated) {
            defer { report.finish() }
            return store.scan { report.yield(($0, $1)) }
        }
        for await (done, total) in steps { (scanned, scanTotal) = (done, total) }
        photos = await scan.value
        Logger().notice("Found \(self.photos.count) RAW photos among \(self.scanTotal) in \((ContinuousClock.now - start) / .seconds(1), format: .fixed(precision: 1)) s")
        do { entries = try journal.load() } catch { notice = .failed(error.localizedDescription) }
        await refreshLibrary()
        phase = .ready
    }

    /// The library can change while the app is in the background. Looking at every photo takes a while in a large one,
    /// so that only happens if there are more or fewer RAW photos than before.
    func lookAgain() async {
        guard phase == .ready || phase == .needsAccess else { return }
        let store = store, count = await Task.detached { store.count() }.value
        if phase == .needsAccess || count != scanTotal { await open() } else { await refreshLibrary() }
    }

    func startTrial() {
        let candidates = waiting
        start(Choices.trial(count: 20, traits: candidates.map(\.traits)).map { candidates[$0] }, isTrial: true)
    }

    func startAll() { start(waiting, isTrial: false) }

    /// Another chance for photos that are left alone because the app ended twice while it was working on them. Something else may have ended it.
    func tryAgain() {
        guard phase == .ready else { return }
        for var entry in failures where entry.reason == .stoppedTheApp {
            (entry.state, entry.reason) = (.started, nil)
            entries[entry.originalID] = entry
        }
        start(waiting.filter { Choices.stoppedTheApp(entries[$0.id]) }, isTrial: false)
    }

    func pause() { job?.cancel() }

    /// Deletes checked originals in batches. The system asks once per batch.
    func deleteOriginals() {
        remove(becoming: .deleted) { $0.deletable } ids: { $0.originalID }
    }

    /// Removes copies that failed the check so that they can be made again.
    func discardBadCopies() {
        remove(becoming: .undone) { $0.badCopies } ids: { $0.copyID ?? "" }
    }

    /// Keeps originals that were changed after their copy was checked. Deleting them would lose the change.
    func setAsideChanged() async {
        let ready = deletable, store = store
        let changed = await Task.detached { store.changed(ready) }.value
        for var entry in ready where changed.contains(entry.originalID) {
            (entry.state, entry.reason, entry.problems, entry.date) = (.failed, .changed, ["changed since"], .now)
            entries[entry.originalID] = entry
            try? journal.append(entry)
        }
    }

    // MARK: -

    private func nextStep(for photo: RAWPhoto) -> Choices.NextStep {
        Choices.nextStep(after: entries[photo.id], inLibrary: library, isRendered: photo.isRendered)
    }

    private func start(_ queue: [RAWPhoto], isTrial: Bool) {
        guard phase == .ready, !queue.isEmpty else { return }
        (phase, queueDone, queueTotal, notice) = (.converting, 0, queue.count, nil)
        UIApplication.shared.isIdleTimerDisabled = true
        job = Task {
            await convert(queue)
            await refreshLibrary()
            if isTrial, !Task.isCancelled { await showTrial(of: queue) }
            UIApplication.shared.isIdleTimerDisabled = false
            phase = .ready
        }
    }

    /// Puts originals and copies side by side in an album.
    private func showTrial(of queue: [RAWPhoto]) async {
        let good = Set(deletable.map(\.originalID)), pairs = queue.filter { good.contains($0.id) }.flatMap { [$0.id, entries[$0.id]?.copyID].compactMap(\.self) }
        do {
            if !pairs.isEmpty { try await store.fillAlbum(Self.trialAlbum, with: pairs) }
            if notice == nil { notice = .trialReady(pairs.count / 2, of: queue.count) }
        } catch { notice = .failed(error.localizedDescription) }
    }

    /// Three photos at a time. Pausing lets the ones in progress finish.
    private func convert(_ queue: [RAWPhoto]) async {
        await withTaskGroup(of: Journal.Entry.self) { group in
            var rest = queue[...], running = 0
            while true {
                while let photo = rest.first, running < (Choices.stoppedTheApp(entries[photo.id]) ? 1 : 3), !Task.isCancelled {
                    guard hasSpace else { notice = .lowSpace; rest = []; break }
                    rest.removeFirst()
                    let previous = entries[photo.id], step = nextStep(for: photo)
                    group.addTask { [store, journal] in await Self.process(photo, step: step, previous: previous, store: store, journal: journal) }
                    running += 1
                }
                guard let entry = await group.next() else { break }
                running -= 1
                queueDone += 1
                entries[entry.originalID] = entry
                if entry.state == .verified, let copyID = entry.copyID { library.insert(copyID) }
            }
        }
    }

    private nonisolated static func process(_ photo: RAWPhoto, step: Choices.NextStep, previous: Journal.Entry?,
                                            store: PhotoStore, journal: Journal) async -> Journal.Entry {
        let latest = OSAllocatedUnfairLock(initialState: previous ?? Journal.Entry(
            originalID: photo.id, copyID: nil, filename: photo.filename, state: .failed, source: nil,
            originalBytes: photo.bytes, copyBytes: 0, problems: [], date: .now))
        @Sendable func record(_ state: Journal.State, _ problems: [String] = [], _ reason: Journal.Reason? = nil) -> Journal.Entry {
            let entry = latest.withLock { $0.state = state; $0.problems = problems; $0.reason = reason; $0.date = .now; return $0 }
            try? journal.append(entry)
            return entry
        }
        do {
            let lastChange = try store.lastChange(of: photo.id)   // before anything is read, so that no later change can go unnoticed
            let known: String? = if case .check(let copyID) = step { copyID } else { nil }
            if known != nil, let previous, try store.wasTouched(since: previous) { return record(.failed, ["changed since"], .changed) }
            latest.withLock { $0.copyID = known; $0.originalModified = lastChange }
            // If the app ends before this photo is done, the journal tells the next run which one it was. The second time it counts as failed from the start.
            _ = Choices.stoppedTheApp(previous) ? record(.failed, ["stopped the app twice"], .stoppedTheApp) : record(known == nil ? .started : .created)
            let copyID = if let known { known } else {
                try await store.makeCopy(of: photo) { id, conversion in
                    latest.withLock { $0.copyID = id; $0.source = conversion.source.rawValue; $0.copyBytes = conversion.bytes }
                    _ = record(.created)
                }
            }
            // On a copy from an earlier run, a difference can be what someone wrote there since.
            let problems = try await store.check(photo, copyID: copyID, repairs: known == nil)
            if try store.lastChange(of: photo.id) != lastChange { return record(.failed, ["changed since"], .changed) }
            return problems.isEmpty ? record(.verified) : record(.failed, problems, .unlike)
        } catch {
            let end = Self.entry(latest.withLock { $0 }, after: error)
            return record(end.state, end.problems, end.reason)
        }
    }

    /// What to write down when something went wrong.
    nonisolated static func entry(_ entry: Journal.Entry, after error: any Error) -> Journal.Entry {
        var entry = entry
        // No answer in time says nothing about a copy: iOS may just have paused the app. The next run looks at it again.
        entry.state = error is Answer.TimedOut && entry.copyID != nil ? .created : .failed
        (entry.problems, entry.reason) = (["\(error)"], PhotoStore.reason(for: error))
        return entry
    }

    private func remove(becoming state: Journal.State, _ choose: @escaping (Runner) -> [Journal.Entry], ids: @escaping (Journal.Entry) -> String) {
        guard phase == .ready else { return }
        (phase, notice) = (.deleting, nil)
        job = Task {
            var removed = 0
            do {
                while true {
                    await refreshLibrary()   // only trust what is in the library right now
                    if state == .deleted { await setAsideChanged() }
                    let batch = Array(choose(self).prefix(1000))
                    if batch.isEmpty { break }
                    try await store.delete(batch.map(ids))
                    for var entry in batch {
                        (entry.state, entry.reason, entry.problems, entry.date) = (state, nil, [], .now)
                        entries[entry.originalID] = entry
                        try journal.append(entry)
                    }
                    if state == .deleted {
                        photos.removeAll { entries[$0.id]?.state == .deleted }
                        scanTotal -= batch.count   // so that coming back to the app does not look like a change
                    }
                    removed += batch.count
                }
            } catch let error as PHPhotosError where error.code == .userCancelled {
                // the user said no; nothing was deleted
            } catch { notice = .failed(error.localizedDescription) }
            if removed > 0 { notice = .deleted(removed) }
            await refreshLibrary()
            phase = .ready
        }
    }

    private func refreshLibrary() async {
        let ids = photos.map(\.id) + entries.values.flatMap { [$0.originalID, $0.copyID].compactMap(\.self) }, store = store
        library = await Task.detached { store.existing(Array(Set(ids))) }.value
    }

    private var hasSpace: Bool {
        let free = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        return Int64(free ?? 0) > minimumFreeSpace
    }
}
