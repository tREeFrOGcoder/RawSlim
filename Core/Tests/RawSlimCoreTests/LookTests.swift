import CoreImage
import Foundation
import Testing
@testable import RawSlimCore

@Suite struct LookTests {
    let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

    /// A picture whose columns alternate between `colour` + `step` and `colour` − `step`, in linear light.
    func striped(_ width: Int, _ height: Int, _ colour: [Float], step: Float) -> CIImage {
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for index in 0..<(width * height) { for channel in 0..<3 { pixels[index * 4 + channel] = colour[channel] + (index % width % 2 == 0 ? step : -step) } }
        return CIImage(bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: width * 16,
                       size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: linear)
    }

    @Test func coloursComeFromTheCameraAndFineDetailsFromTheRAWPicture() throws {
        let raw = striped(1200, 800, [0.5, 0.5, 0.5], step: 0.1), camera = striped(600, 400, [0.7, 0.4, 0.3], step: 0)
        let result = try #require(Look.transfer(from: camera, to: raw))
        #expect(result.extent == raw.extent)
        var pixels = [Float](repeating: 0, count: 64 * 64 * 4)
        CIContext(options: [.workingColorSpace: linear]).render(result, toBitmap: &pixels, rowBytes: 64 * 16, bounds: CGRect(x: 500, y: 300, width: 64, height: 64),
                                                               format: .RGBAf, colorSpace: linear)
        for (channel, wanted) in [Float(0.7), 0.4, 0.3].enumerated() {
            let values = stride(from: channel, to: pixels.count, by: 4).map { pixels[$0] }, mean = values.reduce(0, +) / Float(values.count)
            #expect(abs(mean - wanted) < 0.01)
            #expect(abs(values.map { abs($0 - mean) }.reduce(0, +) / Float(values.count) - 0.1) < 0.01)   // the stripes are as strong as before
        }
    }

    @Test func aPictureOfAnotherShapeIsNotUsed() {
        #expect(Look.transfer(from: striped(600, 600, [0.7, 0.4, 0.3], step: 0), to: striped(1200, 800, [0.5, 0.5, 0.5], step: 0.1)) == nil)
    }
}
