import Foundation

/// Append-only progress log, one JSON object per line. The last line about a photo wins.
public final class Journal: Sendable {
    /// `created`: the copy is in the library but not checked yet. `undone`: the copy was removed again.
    public enum State: String, Codable, Sendable { case created, verified, failed, deleted, undone }

    /// Why a photo is `failed`, as far as it changes what a person can do about it.
    public enum Reason: String, Codable, CaseIterable, Sendable {
        /// The original is in iCloud and not on this device.
        case inCloud
        /// The only finished picture inside the RAW file is too small to go by.
        case smallPicture
        /// Someone changed the original after its copy was checked.
        case changed
        /// The copy differs from its original; `problems` says in what.
        case unlike
        case other
    }

    public struct Entry: Codable, Equatable, Sendable {
        public var originalID: String
        public var copyID: String?
        public var filename: String
        public var state: State
        public var source: String?
        public var originalBytes: Int64
        public var copyBytes: Int64
        public var problems: [String]
        public var reason: Reason?
        public var date: Date

        public init(originalID: String, copyID: String?, filename: String, state: State, source: String?,
                    originalBytes: Int64, copyBytes: Int64, problems: [String], date: Date) {
            self.originalID = originalID; self.copyID = copyID; self.filename = filename; self.state = state
            self.source = source; self.originalBytes = originalBytes; self.copyBytes = copyBytes
            self.problems = problems; self.date = date
        }
    }

    public let url: URL
    private let writing = NSLock()
    public init(url: URL) { self.url = url }

    public func append(_ entry: Entry) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        writing.lock()
        defer { writing.unlock() }
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        var line = try encoder.encode(entry) + Data("\n".utf8)
        let end = try file.seekToEnd()
        if end > 0 {
            // a crash may have left half a line; do not glue the new one onto it
            try file.seek(toOffset: end - 1)
            if try file.read(upToCount: 1) != Data("\n".utf8) { line = Data("\n".utf8) + line }
        }
        try file.write(contentsOf: line)
        try file.synchronize()
    }

    /// The latest entry for every photo, keyed by the original's ID. Damaged lines are skipped.
    public func load() throws -> [String: Entry] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try Data(contentsOf: url).split(separator: UInt8(ascii: "\n")).reduce(into: [:]) { entries, line in
            if let entry = try? decoder.decode(Entry.self, from: Data(line)) { entries[entry.originalID] = entry }
        }
    }
}
