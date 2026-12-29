import CoreImage
import Photos
import RawSlimCore
import UIKit

/// Sets up photos in the library of a simulator. Real DNGs are private, so they come from the folder in RAWSLIM_SAMPLES.
enum Library {
    static let samples: [URL] = {
        guard let path = ProcessInfo.processInfo.environment["RAWSLIM_SAMPLES"] else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(at: URL(filePath: path), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension.lowercased() == "dng" }.map { $0.resolvingSymlinksInPath() }.sorted { $0.path < $1.path }
    }()

    static func add(_ file: URL, alternate: URL? = nil, _ adjust: @escaping @Sendable (PHAssetCreationRequest) -> Void = { _ in }) async throws -> String {
        try await identifier { 
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, fileURL: file, options: nil)
            if let alternate { request.addResource(with: .alternatePhoto, fileURL: alternate, options: nil) }
            adjust(request)
            return request.placeholderForCreatedAsset
        }
    }

    static func makeAlbum(_ title: String, with ids: [String]) async throws -> String {
        try await identifier {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            request.addAssets(ids.compactMap(asset) as NSArray)
            return request.placeholderForCreatedAssetCollection
        }
    }

    private static func identifier(_ change: @escaping @Sendable () -> PHObjectPlaceholder?) async throws -> String {
        nonisolated(unsafe) var id = ""
        try await PHPhotoLibrary.shared().performChanges { id = change()?.localIdentifier ?? "" }
        return id
    }

    static func asset(_ id: String) -> PHAsset? {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: options).firstObject
    }

    static func filename(_ id: String) -> String? { asset(id)?.extendedMetadata.originalFilename }

    static func contents(ofAlbum id: String, hidden: Bool = false) -> [String] {
        guard let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else { return [] }
        let options = PHFetchOptions()
        options.includeHiddenAssets = hidden
        var ids: [String] = []
        PHAsset.fetchAssets(in: album, options: options).enumerateObjects { asset, _, _ in ids.append(asset.localIdentifier) }
        return ids
    }

    static func change(_ id: String, _ adjust: @escaping @Sendable (PHAssetChangeRequest) -> Void) async throws {
        try await PHPhotoLibrary.shared().performChanges { if let asset = asset(id) { adjust(PHAssetChangeRequest(for: asset)) } }
    }

    /// Crops a photo to its left half the way a photo editor would. Like the phone's own finished pictures, the result has no time zone.
    static func cropToLeftHalf(_ id: String) async throws {
        try await edit(id) { $0.cropped(to: CGRect(x: 0, y: 0, width: ($0.extent.width / 2).rounded(), height: $0.extent.height)) }
    }

    static func invertColours(_ id: String) async throws {
        try await edit(id) { $0.applyingFilter("CIColorInvert") }
    }

    private static func edit(_ id: String, _ change: (CIImage) -> CIImage) async throws {
        guard let asset = asset(id) else { return }
        let input = await withCheckedContinuation { done in
            asset.requestContentEditingInput(with: nil) { input, _ in nonisolated(unsafe) let input = input; done.resume(returning: input) }
        }
        guard let input, let url = input.fullSizeImageURL, let whole = CIImage(contentsOf: url)?.oriented(forExifOrientation: input.fullSizeImageOrientation) else { return }
        let output = PHContentEditingOutput(contentEditingInput: input)
        output.adjustmentData = PHAdjustmentData(formatIdentifier: "io.github.treefrogcoder.rawslim.tests", formatVersion: "1", data: Data([1]))
        try CIContext().writeJPEGRepresentation(of: change(whole.settingProperties([:])), to: output.renderedContentURL, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
        nonisolated(unsafe) let edit = output
        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest(for: asset).contentEditingOutput = edit }
    }

    static func jpeg(in folder: URL) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).jpg")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { context in
            UIColor.orange.setFill(); context.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        }
        try image.jpegData(compressionQuality: 0.9)!.write(to: url)
        return url
    }
}
