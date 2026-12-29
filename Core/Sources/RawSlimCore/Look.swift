import CoreImage
import CoreImage.CIFilterBuiltins

/// Gives a full-size picture the look of the camera's own smaller one.
///
/// Everything the smaller picture can show comes from it: brightness, colours, sharpening. Only what is finer comes from the
/// full-size picture. So it looks the same as before at normal size and has the details of the RAW data when zoomed in.
enum Look {
    /// `picture` plus the difference between `camera` and `picture` at the size of `camera`.
    /// - Returns: nil if the pictures have different shapes and so do not line up.
    static func transfer(from camera: CIImage, to picture: CIImage) -> CIImage? {
        let shape = { (image: CIImage) in image.extent.width / image.extent.height }
        guard abs(shape(camera) / shape(picture) - 1) < 0.01 else { return nil }
        // Without the intermediate Core Image merges shrinking and stretching into nothing, and no detail of `picture` is left.
        let small = fit(picture, to: camera.extent).insertingIntermediate(cache: true)
        // Core Image cuts off negative values when it combines pictures, so every step stays between 0 and 1.
        let difference = mix(camera, scale(small, by: -1, plus: 1), 0.5)   // (camera − small + 1) / 2
        let third = mix(picture, fit(difference, to: picture.extent), 1 / 3)   // (picture + camera − small + 1) / 3
        return scale(third, by: 3, plus: -1).cropped(to: picture.extent)
    }

    /// `share` of `a` and the rest of `b`.
    private static func mix(_ a: CIImage, _ b: CIImage, _ share: Float) -> CIImage {
        let filter = CIFilter.mix()
        (filter.inputImage, filter.backgroundImage, filter.amount) = (a, b, share)
        return filter.outputImage!
    }

    private static func scale(_ image: CIImage, by factor: CGFloat, plus bias: CGFloat) -> CIImage {
        let filter = CIFilter.colorMatrix()
        (filter.inputImage, filter.rVector, filter.gVector, filter.bVector) =
            (image, CIVector(x: factor, y: 0, z: 0), CIVector(x: 0, y: factor, z: 0), CIVector(x: 0, y: 0, z: factor))
        filter.biasVector = CIVector(x: bias, y: bias, z: bias)
        return filter.outputImage!
    }

    private static func fit(_ image: CIImage, to target: CGRect) -> CIImage {
        let from = image.extent
        return image.clampedToExtent().transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY)
            .scaledBy(x: target.width / from.width, y: target.height / from.height).translatedBy(x: -from.minX, y: -from.minY), highQualityDownsample: true).cropped(to: target)
    }
}
