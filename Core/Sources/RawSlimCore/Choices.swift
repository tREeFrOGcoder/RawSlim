import Foundation

/// Decisions that must not go wrong, kept apart from the photo library so that they can be tested.
public enum Choices {
    public enum NextStep: Equatable, Sendable { case convert, check(copyID: String), nothing }

    /// Picks photos for a trial run so that every trait (favorite, hidden, in an album, edited, each year…) shows up at least once if it can.
    public static func trial(count: Int, traits: [Set<String>]) -> [Int] {
        guard traits.count > count else { return Array(traits.indices) }
        var missing = traits.reduce(into: Set<String>()) { $0.formUnion($1) }
        var picked: [Int] = []
        while picked.count < count, !missing.isEmpty,
              let best = traits.indices.max(by: { traits[$0].intersection(missing).count < traits[$1].intersection(missing).count }) {
            picked.append(best)
            missing.subtract(traits[best])
        }
        // fill up with photos spread evenly over the library
        var taken = Set(picked), step = 0
        while picked.count < count {
            let index = (step * traits.count / count + traits.count / (count * 2)) % traits.count
            if let free = (index..<traits.count).first(where: { !taken.contains($0) }) ?? traits.indices.first(where: { !taken.contains($0) }) {
                picked.append(free); taken.insert(free)
            }
            step += 1
        }
        return picked.sorted()
    }

    /// Originals that may be deleted: checked, not deleted yet, and both the original and its copy are in the library right now.
    public static func deletable(_ entries: [String: Journal.Entry], inLibrary: Set<String>) -> [Journal.Entry] {
        entries.values.filter { entry in
            entry.state == .verified && !wasCheckedByVersionOne(entry) && inLibrary.contains(entry.originalID) && entry.copyID.map(inLibrary.contains) == true
        }.sorted { $0.originalID < $1.originalID }
    }

    /// Version 1.0 missed some differences, so its copies are checked once more.
    private static func wasCheckedByVersionOne(_ entry: Journal.Entry) -> Bool { entry.state == .verified && entry.originalModified == nil }

    /// Photos whose copy passed the check and is still there.
    public static func converted(_ entries: [String: Journal.Entry], inLibrary: Set<String>) -> [Journal.Entry] {
        entries.values.filter { ($0.state == .verified || $0.state == .deleted) && $0.copyID.map(inLibrary.contains) == true }
    }

    /// Photos that could not be converted, or whose copy did not pass the check.
    public static func failures(_ entries: [String: Journal.Entry], inLibrary: Set<String>) -> [Journal.Entry] {
        entries.values.filter { $0.state == .failed && inLibrary.contains($0.originalID) }.sorted { $0.filename < $1.filename }
    }

    /// Copies that did not pass the check and may be removed. If the original is gone, its copy is all that is left and stays.
    public static func badCopies(_ entries: [String: Journal.Entry], inLibrary: Set<String>) -> [Journal.Entry] {
        failures(entries, inLibrary: inLibrary).filter { $0.copyID.map(inLibrary.contains) == true }
    }

    /// Whether the app ended before it was done with a photo. Such photos come last and one at a time, so that they cannot hold up the others.
    /// An entry with a reason was written after something else went wrong, and the app went on.
    public static func stoppedTheApp(_ entry: Journal.Entry?) -> Bool { (entry?.state == .started || entry?.state == .created) && entry?.reason == nil }

    /// What is left to do for a photo, given its last journal entry. `isRendered`: the phone has a finished picture of it, because it was edited or cropped.
    public static func nextStep(after entry: Journal.Entry?, inLibrary: Set<String>, isRendered: Bool = false) -> NextStep {
        guard let entry, entry.state != .undone else { return .convert }
        if entry.state == .failed, entry.reason == .stoppedTheApp || (entry.reason == .smallPicture && !isRendered) { return .nothing }   // trying again would end the same way
        guard let copyID = entry.copyID, inLibrary.contains(copyID) else { return .convert }
        return entry.state == .started || entry.state == .created || wasCheckedByVersionOne(entry) ? .check(copyID: copyID) : .nothing
    }
}
