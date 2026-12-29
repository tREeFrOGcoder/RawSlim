import CoreGraphics

public enum ImageCompare {
    /// Mean difference per channel (0...255) after shrinking both images to a small grid. nil if the shapes differ.
    public static func meanDifference(_ a: CGImage, _ b: CGImage) -> Double? {
        parts(of: a, and: b).map(mean)
    }

    /// Whether both show the same photo. Two different photos are usually 30 and more apart on average.
    /// A missing piece hardly moves the average, so no part of the picture may be far off either.
    public static func isSame(_ a: CGImage, _ b: CGImage, within limit: Double = 12) -> Bool {
        guard let parts = parts(of: a, and: b) else { return false }
        // Among good copies the worst part is 5 off. A black piece differs by as much as was bright there, which is little in a dark photo.
        return mean(parts) <= limit && parts.allSatisfy { $0.difference <= min(20, ($0.brightness + 4) / 2) }
    }

    /// Whether `copy` is black and white although `original` is not. The little colour of a nearly black picture counts as well.
    public static func hasLostColour(_ copy: CGImage, from original: CGImage) -> Bool {
        let copy = colour(of: copy)
        return copy.spread < min(2, copy.brightness / 10) && colour(of: original).spread > 6
    }

    // MARK: -

    /// About a hundredth of both pictures.
    private struct Part { var difference = 0.0, brightness = 0.0, cells = 0.0 }

    private static func mean(_ parts: [Part]) -> Double { parts.reduce(0) { $0 + $1.difference * $1.cells } / parts.reduce(0) { $0 + $1.cells } }

    private static func parts(of a: CGImage, and b: CGImage) -> [Part]? {
        let shapes = [a, b].map { Double($0.width) / Double($0.height) }
        guard abs(shapes[0] / shapes[1] - 1) < 0.02 else { return nil }
        let height = 64, width = max(1, Int((64 * shapes[0]).rounded())), side = 8
        guard let left = grid(a, width, height), let right = grid(b, width, height) else { return nil }
        return stride(from: 0, to: height, by: side).flatMap { top in
            stride(from: 0, to: width, by: side).map { start in
                var difference = 0, sums = [0, 0], count = 0
                for y in top..<min(top + side, height) {
                    for index in (y * width + start) * 4 ..< (y * width + min(start + side, width)) * 4 where index % 4 != 3 {
                        difference += abs(Int(left[index]) - Int(right[index]))
                        sums[0] += Int(left[index]); sums[1] += Int(right[index]); count += 1
                    }
                }
                return Part(difference: Double(difference) / Double(count), brightness: Double(max(sums[0], sums[1])) / Double(count), cells: Double(count))
            }
        }
    }

    /// How far the channels are apart on average, which is 0 in a black and white picture, and how bright the brightest one is.
    private static func colour(of image: CGImage) -> (spread: Double, brightness: Double) {
        guard let pixels = grid(image, 64, 64) else { return (0, 0) }
        var spread = 0, brightness = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let channels = pixels[index..<index + 3].map(Int.init), brightest = channels.max() ?? 0
            spread += brightest - (channels.min() ?? 0)
            brightness += brightest
        }
        let count = Double(pixels.count / 4)
        return (Double(spread) / count, Double(brightness) / count)
    }

    private static func grid(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
