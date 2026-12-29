import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Real DNGs are private and large, so they stay out of the repository.
/// Point RAWSLIM_SAMPLES at a folder of DNGs to run the tests that need them.
enum Samples {
    static let all: [URL] = {
        guard let path = ProcessInfo.processInfo.environment["RAWSLIM_SAMPLES"] else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "dng" }.map { $0.resolvingSymlinksInPath() }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }()
    static var available: Bool { !all.isEmpty }
}

final class TemporaryFolder {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("rawslim-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func file(_ name: String) -> URL { url.appendingPathComponent(name) }
    var contents: [String] { (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] }
}

/// A picture with enough structure that a wrong copy cannot pass for the right one.
func testImage(width: Int, height: Int, flipped: Bool = false) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    for column in 0..<8 {
        for row in 0..<6 {
            let c = flipped ? 7 - column : column
            context.setFillColor(red: CGFloat(c) / 7, green: CGFloat(row) / 5, blue: CGFloat((c + row) % 3) / 2, alpha: 1)
            context.fill(CGRect(x: column * width / 8, y: row * height / 6, width: width / 8 + 1, height: height / 6 + 1))
        }
    }
    return context.makeImage()!
}

func jpegData(_ image: CGImage, properties: [CFString: Any] = [:]) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

func decode(_ url: URL) -> CGImage? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

func decode(_ data: Data) -> CGImage? {
    CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

/// Builds just enough of a DNG (TIFF) to exercise the preview finder.
struct FakeDNG {
    struct Directory {
        var width: Int, height: Int
        var compression = 7            // 7 = JPEG
        var photometric = 6            // 6 = YCbCr (a picture), 34892 = linear RAW, 52527 = semantic mask
        var payload = Data()
        var crop: [Int] = []           // DefaultCropSize, written as fractions the way cameras do
    }
    var main: Directory
    var children: [Directory] = []
    var orientation: Int?
    var offsets: [Int: String] = [:]   // EXIF tag -> text, for example 0x9011: "+08:00"
    var bigEndian = false

    func data() -> Data {
        var out = Data()
        func put(_ value: Int, _ bytes: Int) -> Data {
            let shifts = (0..<bytes).map { bigEndian ? (bytes - 1 - $0) * 8 : $0 * 8 }
            return Data(shifts.map { UInt8((value >> $0) & 0xFF) })
        }
        out += Data((bigEndian ? "MM" : "II").utf8) + put(42, 2) + put(8, 4)
        let directorySize = { (entries: Int) in 2 + entries * 12 + 4 }
        let mainEntries = 6 + (children.isEmpty ? 0 : 1) + (offsets.isEmpty ? 0 : 1) + (orientation == nil ? 0 : 1)
        var childOffsets: [Int] = [], cursor = 8 + directorySize(mainEntries)
        for child in children { childOffsets.append(cursor); cursor += child.crop.isEmpty ? directorySize(6) : directorySize(7) + 16 }
        let childTable = cursor
        if children.count > 1 { cursor += children.count * 4 }
        let exifAt = cursor
        if !offsets.isEmpty { cursor += directorySize(offsets.count) + offsets.count * 7 }
        var payloadOffsets: [Int] = []
        for directory in [main] + children { payloadOffsets.append(cursor); cursor += directory.payload.count }

        func entry(_ tag: Int, short value: Int) -> Data { put(tag, 2) + put(3, 2) + put(1, 4) + put(value, 2) + put(0, 2) }
        func entry(_ tag: Int, long value: Int, count: Int = 1) -> Data { put(tag, 2) + put(4, 2) + put(count, 4) + put(value, 4) }
        func directory(_ d: Directory, payloadAt: Int, withChildren: Bool) -> Data {
            var body = put(withChildren ? mainEntries : d.crop.isEmpty ? 6 : 7, 2)
            body += entry(0x100, long: d.width) + entry(0x101, long: d.height) + entry(0x103, short: d.compression)
            body += entry(0x106, short: d.photometric) + entry(0x111, long: payloadAt)
            if withChildren, let orientation { body += entry(0x112, short: orientation) }
            body += entry(0x117, long: d.payload.count)
            if withChildren && !children.isEmpty {
                body += entry(0x14A, long: children.count > 1 ? childTable : childOffsets[0], count: children.count)
            }
            if withChildren && !offsets.isEmpty { body += entry(0x8769, long: exifAt) }
            guard !d.crop.isEmpty else { return body + put(0, 4) }
            let table = out.count + directorySize(7)
            let fractions = d.crop.map { put($0 * 10, 4) + put(10, 4) }.reduce(Data(), +)
            return body + put(0xC620, 2) + put(5, 2) + put(d.crop.count, 4) + put(table, 4) + put(0, 4) + fractions + Data(count: 16 - fractions.count)
        }
        out += directory(main, payloadAt: payloadOffsets[0], withChildren: true)
        for (i, child) in children.enumerated() { out += directory(child, payloadAt: payloadOffsets[i + 1], withChildren: false) }
        if children.count > 1 { for offset in childOffsets { out += put(offset, 4) } }
        if !offsets.isEmpty {
            let texts = exifAt + directorySize(offsets.count), sorted = offsets.sorted { $0.key < $1.key }
            out += put(offsets.count, 2)
            for (i, item) in sorted.enumerated() { out += put(item.key, 2) + put(2, 2) + put(7, 4) + put(texts + i * 7, 4) }
            out += put(0, 4)
            for item in sorted { out += Data(item.value.utf8) + Data([0]) }
        }
        for d in [main] + children { out += d.payload }
        return out
    }
}
