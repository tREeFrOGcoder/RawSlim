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
    enum Notice { case lowSpace, trialReady, deleted(Int), failed(String) }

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
    private var job: Task<Void, Never>?
    private let store = PhotoStore(workFolder: URL.temporaryDirectory.appending(path: "work"))
    private let journal: Journal

    /// The journal lives in `folder`; in Documents it can be read from a Mac.
    init(folder: URL = .documentsDirectory) { journal = Journal(url: folder.appending(path: "journal.jsonl")) }

    /// Photos that still need work.
    var waiting: [RAWPhoto] { photos.filter { nextStep(for: $0) != .nothing } }
    var deletable: [Journal.Entry] { Choices.deletable(entries, inLibrary: library) }
    var failures: [Journal.Entry] { Choices.failures(entries, inLibrary: library) }
    var badCopies: [Journal.Entry] { Choices.badCopies(entries, inLibrary: library) }
    /// iOS keeps hidden photos from every app while the Hidden album is locked, so finding none may just mean that it is.
    var foundHiddenPhotos: Bool { photos.contains { $0.facts.isHidden } }

    func open() async {
        guard phase != .converting, phase != .deleting else { return }   // the system may bring the window back during a run
        try? FileManager.default.removeItem(at: store.workFolder)   // left over from a crash
        guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else { phase = .needsAccess; return }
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

    func startTrial() {
        let candidates = waiting
        start(Choices.trial(count: 20, traits: candidates.map(\.traits)).map { candidates[$0] }, isTrial: true)
    }

    func startAll() { start(waiting, isTrial: false) }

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
            if isTrial, !Task.isCancelled {
                let pairs = queue.flatMap { [$0.id, entries[$0.id]?.copyID].compactMap(\.self) }
                do { try await store.fillAlbum(Self.trialAlbum, with: pairs); notice = .trialReady } catch { notice = .failed(error.localizedDescription) }
            }
            UIApplication.shared.isIdleTimerDisabled = false
            phase = .ready
        }
    }

    /// Three photos at a time. Pausing lets the ones in progress finish.
    private func convert(_ queue: [RAWPhoto]) async {
        await withTaskGroup(of: Journal.Entry.self) { group in
            var rest = queue[...], running = 0
            while true {
                while running < 3, !Task.isCancelled, let photo = rest.popFirst() {
                    guard hasSpace else { notice = .lowSpace; rest = []; break }
                    let previous = entries[photo.id], step = nextStep(for: photo)
                    group.addTask { [store, journal] in await Self.process(photo, step: step, previous: previous, store: store, journal: journal) }
                    running += 1
                }
                guard let entry = await group.next() else { break }
                running -= 1
                queueDone += 1
                entries[entry.originalID] = entry
                if let copyID = entry.copyID { library.insert(copyID) }
            }
        }
    }

    private nonisolated static func process(_ photo: RAWPhoto, step: Choices.NextStep, previous: Journal.Entry?,
                                            store: PhotoStore, journal: Journal) async -> Journal.Entry {
        let latest = OSAllocatedUnfairLock(initialState: previous ?? Journal.Entry(
            originalID: photo.id, copyID: nil, filename: photo.filename, state: .failed, source: nil,
            originalBytes: photo.bytes, copyBytes: 0, problems: [], date: .now))
        @Sendable func record(_ state: Journal.State, _ problems: [String] = [], _ reason: Journal.Reason? = nil, at date: Date = .now) -> Journal.Entry {
            let entry = latest.withLock { $0.state = state; $0.problems = problems; $0.reason = reason; $0.date = date; return $0 }
            try? journal.append(entry)
            return entry
        }
        do {
            let copyID: String
            if case .check(let known) = step { copyID = known } else {
                latest.withLock { $0.copyID = nil }
                copyID = try await store.makeCopy(of: photo) { id, conversion in
                    latest.withLock { $0.copyID = id; $0.source = conversion.source.rawValue; $0.copyBytes = conversion.bytes }
                    _ = record(.created)
                }
            }
            let beforeCheck = Date.now   // changes from here on are not covered by it
            let problems = try await store.check(photo, copyID: copyID)
            return problems.isEmpty ? record(.verified, at: beforeCheck) : record(.failed, problems, .unlike, at: beforeCheck)
        } catch {
            return record(.failed, ["\(error)"], PhotoStore.reason(for: error))
        }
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
                        (entry.state, entry.date) = (state, .now)
                        entries[entry.originalID] = entry
                        try journal.append(entry)
                    }
                    if state == .deleted { photos.removeAll { entries[$0.id]?.state == .deleted } }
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
        return (free ?? 0) > 1_500_000_000
    }
}
