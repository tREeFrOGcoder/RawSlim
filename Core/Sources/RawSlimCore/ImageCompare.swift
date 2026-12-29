import CoreGraphics

public enum ImageCompare {
    /// Mean difference per channel (0...255) after shrinking both images to a small grid. nil if the shapes differ.
    public static func meanDifference(_ a: CGImage, _ b: CGImage) -> Double? {
        let shapes = [a, b].map { Double($0.width) / Double($0.height) }
        guard abs(shapes[0] / shapes[1] - 1) < 0.02 else { return nil }
        let height = 64, width = max(1, Int((64 * shapes[0]).rounded()))
        guard let left = grid(a, width, height), let right = grid(b, width, height) else { return nil }
        var total = 0
        for index in left.indices where index % 4 != 3 { total += abs(Int(left[index]) - Int(right[index])) }
        return Double(total) / Double(width * height * 3)
    }

    /// Whether both show the same photo. Two different photos are usually 30 and more apart.
    public static func isSame(_ a: CGImage, _ b: CGImage, within limit: Double = 12) -> Bool {
        meanDifference(a, b).map { $0 <= limit } ?? false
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
