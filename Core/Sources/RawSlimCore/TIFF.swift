import Foundation

/// A DNG is a TIFF: a list of directories, each a table of tags.
struct TIFF {
    enum Tag: Int {
        case subfileType = 0xFE, width = 0x100, height = 0x101, defaultCropSize = 0xC620, compression = 0x103, photometric = 0x106
        case stripOffsets = 0x111, orientation = 0x112, stripByteCounts = 0x117, subDirectories = 0x14A
        case exif = 0x8769, offsetTime = 0x9010, offsetTimeOriginal = 0x9011, offsetTimeDigitized = 0x9012
    }

    struct Directory {
        var values: [Tag: [Int]] = [:]
        var texts: [Tag: String] = [:]
        subscript(_ tag: Tag) -> [Int]? { values[tag] }
        func value(_ tag: Tag) -> Int { values[tag]?.first ?? 0 }
        var pixels: Double { Double(value(.width)) * Double(value(.height)) }   // damaged files claim sizes that no Int can hold
        /// The full-size sensor data, either still in its colour mosaic or already demosaiced as in Apple ProRAW.
        var isRAW: Bool { value(.subfileType) == 0 && [32803, 34892].contains(value(.photometric)) }
        /// JPEG-compressed YCbCr in one piece. RAW data and masks are JPEG-compressed too, but not YCbCr.
        var isJPEGPicture: Bool { value(.compression) == 7 && value(.photometric) == 6 && values[.stripOffsets]?.count == 1 }
        /// A finished picture in a form this app cannot read. Uncompressed ones do not count: they are tiny thumbnails.
        var isUnknownPicture: Bool { value(.subfileType) & 1 == 1 && value(.compression) != 1 && !isJPEGPicture }
    }

    let data: Data
    let bigEndian: Bool

    init(_ data: Data) throws {
        self.data = data
        switch data.prefix(4) {
        case Data([0x49, 0x49, 42, 0]): bigEndian = false
        case Data([0x4D, 0x4D, 0, 42]): bigEndian = true
        default: throw EmbeddedPreview.Failure.notTIFF
        }
    }

    func bytes(at offset: Int, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, offset <= data.count - count else { throw EmbeddedPreview.Failure.truncated }
        return Data(data[(data.startIndex + offset)..<(data.startIndex + offset + count)])
    }

    private func integer(_ offset: Int, size: Int) throws -> Int {
        let raw = try bytes(at: offset, count: size)
        return (bigEndian ? Array(raw) : raw.reversed()).reduce(0) { $0 << 8 | Int($1) }
    }

    func uint32(_ offset: Int) throws -> Int { try integer(offset, size: 4) }

    /// The main directory and the ones below it.
    func directories() throws -> [Directory] {
        let main = try directory(at: uint32(4))
        return try [main] + (main[.subDirectories] ?? []).map(directory(at:))
    }

    /// Width and height of the photo in the RAW data. ImageIO answers with these on the Mac, but with the preview's on iOS.
    func rawSize() throws -> [Int]? {
        guard let raw = try directories().first(where: \.isRAW) else { return nil }
        if let crop = raw[.defaultCropSize], crop.count == 2 { return crop }
        return [raw.value(.width), raw.value(.height)]
    }

    func directory(at offset: Int) throws -> Directory {
        var directory = Directory()
        for index in 0..<(try integer(offset, size: 2)) {
            let entry = offset + 2 + index * 12
            guard let tag = Tag(rawValue: try integer(entry, size: 2)) else { continue }
            let type = try integer(entry + 2, size: 2)
            guard let size = [2: 1, 3: 2, 4: 4, 5: 8, 13: 4][type] else { continue }   // text, SHORT, LONG, fraction, directory
            let count = try uint32(entry + 4)
            guard count <= 4096 else { continue }   // tiled RAW data; a preview is one piece
            let start = size * count <= 4 ? entry + 8 : try uint32(entry + 8)
            if type == 2 {
                directory.texts[tag] = String(decoding: try bytes(at: start, count: count).prefix { $0 != 0 }, as: UTF8.self)
                continue
            }
            directory.values[tag] = try (0..<count).map { index in
                let value = start + index * size
                return type == 5 ? try uint32(value) / max(uint32(value + 4), 1) : try integer(value, size: size)
            }
        }
        return directory
    }
}
