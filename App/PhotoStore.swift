import CoreLocation
import os
import Photos
import RawSlimCore
import UIKit
import UniformTypeIdentifiers

/// A RAW photo in the library and everything about it that has to survive.
struct RAWPhoto: Identifiable, Sendable {
    let id: String
    let filename: String
    let bytes: Int64
    let facts: AssetFacts
    /// The phone has a finished picture of it, because it was edited or cropped.
    let isRendered: Bool
    /// What makes this photo worth including in a trial run.
    let traits: Set<String>
}

/// All access to the photo library.
struct PhotoStore: Sendable {
    enum Failure: Error { case missing, unsupported, noPicture, notCreated }

    let workFolder: URL

    // MARK: - Reading

    /// Every photo whose only original is a DNG, oldest first. RAW+JPEG pairs have a finished picture already, and cameras' own RAW formats stay as they are.
    func scan(progress: @Sendable (Int, Int) -> Void) -> [RAWPhoto] {
        let albumsByPhoto = albumsByPhoto(), options = Self.everything
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let all = Self.rawPhotos(options)
        var photos: [RAWPhoto] = []
        for index in 0..<all.count {
            if index % 100 == 0 { progress(index, all.count) }
            autoreleasepool {
                let asset = all.object(at: index)
                let resources = PHAssetResource.assetResources(for: asset)
                guard let raw = Self.onlyDNG(in: resources) else { return }
                let facts = facts(of: asset, albums: albumsByPhoto[asset.localIdentifier] ?? [])
                let isRendered = resources.contains { $0.type == .fullSizePhoto }
                photos.append(RAWPhoto(id: asset.localIdentifier, filename: raw.filename ?? "photo.dng", bytes: raw.dataSize.map(Int64.init) ?? 0, facts: facts,
                                       isRendered: isRendered, traits: Self.traits(of: asset, facts: facts, isRendered: isRendered)))
            }
        }
        progress(all.count, all.count)
        return photos
    }

    /// How many photos `scan` has to look at. Quick, unlike the scan itself.
    func count() -> Int { Self.rawPhotos(Self.everything).count }

    /// Which of these photos are in the library right now. Recently Deleted does not count.
    func existing(_ ids: [String]) -> Set<String> {
        var found: Set<String> = []
        for start in stride(from: 0, to: ids.count, by: 2000) {
            let chunk = Array(ids[start..<min(start + 2000, ids.count)])
            PHAsset.fetchAssets(withLocalIdentifiers: chunk, options: Self.everything).enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
        }
        return found
    }

    /// Which originals someone touched after they were copied: a label, the date or place, an edit, another album.
    func changed(_ entries: [Journal.Entry]) -> Set<String> {
        let albumsByPhoto = albumsByPhoto(), entryByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.originalID, $0) })
        var changed: Set<String> = []
        for start in stride(from: 0, to: entries.count, by: 2000) {
            let ids = entries[start..<min(start + 2000, entries.count)].map(\.originalID)
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.everything).enumerateObjects { asset, _, _ in
                guard let entry = entryByID[asset.localIdentifier], let copyID = entry.copyID else { return }
                let isInSameAlbums = albumsByPhoto[entry.originalID, default: []].isSubset(of: albumsByPhoto[copyID, default: []])
                if !isInSameAlbums || Self.wasTouched(asset, since: entry) { changed.insert(entry.originalID) }
            }
        }
        return changed
    }

    /// When a photo was last changed, in seconds since 2001. Converting it does not move this.
    func lastChange(of id: String) throws -> Double { Self.lastChange(of: try asset(id)) }
    private static func lastChange(of asset: PHAsset) -> Double { asset.modificationDate?.timeIntervalSinceReferenceDate ?? 0 }

    func wasTouched(since entry: Journal.Entry) throws -> Bool { Self.wasTouched(try asset(entry.originalID), since: entry) }

    /// Compares for equality, because a change can come from another device whose clock is behind.
    /// Version 1.0 only wrote down the time of the check, rounded down. When in doubt, the original counts as touched and is kept.
    private static func wasTouched(_ original: PHAsset, since entry: Journal.Entry) -> Bool {
        let now = lastChange(of: original)
        return entry.originalModified.map { $0 != now } ?? (now > entry.date.timeIntervalSinceReferenceDate)
    }

    // MARK: - Converting

    /// Puts a finished picture next to its RAW original. `created` runs just before the library commits the copy.
    func makeCopy(of photo: RAWPhoto, created: @escaping @Sendable (String, Conversion) -> Void) async throws -> String {
        let asset = try asset(photo.id)
        let facts = facts(of: asset, albums: albums(containing: asset))   // not the ones from the scan, which may be hours old
        let resources = PHAssetResource.assetResources(for: asset)
        guard let raw = Self.onlyDNG(in: resources) else { throw Failure.unsupported }

        let folder = workFolder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let dng = folder.appending(path: "original.dng"), name = (photo.filename as NSString).deletingPathExtension
        try await export(raw, to: dng)
        let place = asset.location.map {
            Place(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude, altitude: $0.verticalAccuracy > 0 ? $0.altitude : nil)
        }
        let conversion: Conversion
        if let finished = resources.first(where: { $0.type == .fullSizePhoto }) {
            let render = folder.appending(path: "render")
            try await export(finished, to: render)
            conversion = try autoreleasepool { try Converter.adopt(render: render, dng: dng, into: folder, name: name, place: place) }
        } else if asset.hasAdjustments {
            throw Failure.unsupported   // edited, but the finished picture is not on this device
        } else {
            conversion = try await Converter.convert(dng: dng, into: folder, name: name, place: place)
        }
        return try await add(conversion, nextTo: asset, facts: facts, created: created)
    }

    private func add(_ conversion: Conversion, nextTo original: PHAsset, facts: AssetFacts,
                     created: @escaping @Sendable (String, Conversion) -> Void) async throws -> String {
        let copyID = OSAllocatedUnfairLock<String?>(initialState: nil)
        let albums = userAlbums().filter { facts.albums.contains($0.localIdentifier) }
        try await change {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = conversion.url.lastPathComponent
            options.shouldMoveFile = true   // no second copy: the phone may be nearly full
            // Hand over a file rather than data: iOS 26.6 was reported to drop the EXIF of photos added as data.
            request.addResource(with: .photo, fileURL: conversion.url, options: options)
            request.isFavorite = facts.isFavorite
            request.isHidden = facts.isHidden
            request.caption = facts.caption ?? ""   // nil would let a caption through that is only in the file
            facts.keywords.forEach(request.addKeyword)
            if let rating = PHAsset.Rating(rawValue: facts.rating) { request.rating = rating }
            guard let placeholder = request.placeholderForCreatedAsset else { return }
            for album in albums {
                let contents = PHAsset.fetchAssets(in: album, options: Self.everything), position = contents.index(of: original)
                guard position != NSNotFound, let change = PHAssetCollectionChangeRequest(for: album, assets: contents) else { continue }
                change.insertAssets([placeholder] as NSArray, at: IndexSet(integer: position + 1))
            }
            copyID.withLock { $0 = placeholder.localIdentifier }
            created(placeholder.localIdentifier, conversion)
        }
        guard let id = copyID.withLock({ $0 }) else { throw Failure.notCreated }
        return id
    }

    /// Compares a copy with its original inside the library and returns what is different. `repairs`: corrects first what the file got wrong.
    func check(_ photo: RAWPhoto, copyID: String, repairs: Bool = true) async throws -> [String] {
        let original = try asset(photo.id), copy = try asset(copyID)
        let expected = facts(of: original, albums: albums(containing: original)), found = facts(of: copy, albums: albums(containing: copy))
        var lost = expected.lost(in: found)
        let wrong = Set(lost)
        if repairs, !wrong.isDisjoint(with: ["date", "time zone", "place", "caption", "keywords"]) {
            // The library can know better than the file: what was corrected or taken off by hand, or corrected by the system.
            try await change {
                let request = PHAssetChangeRequest(for: copy)
                if wrong.contains("date") { request.creationDate = original.creationDate }
                if !wrong.isDisjoint(with: ["date", "time zone"]) { request.timeZone = original.extendedMetadata.timeZone }
                if wrong.contains("place") { request.location = original.location }
                if wrong.contains("caption") { request.caption = expected.caption ?? "" }
                found.keywords.subtracting(expected.keywords).forEach(request.removeKeyword)
                expected.keywords.subtracting(found.keywords).forEach(request.addKeyword)
            }
            let repaired = try asset(copyID)
            lost = expected.lost(in: facts(of: repaired, albums: albums(containing: repaired)))
        }
        if try await !isSamePicture(copy, as: original) { lost.append("picture") }
        return lost
    }

    private func isSamePicture(_ copy: PHAsset, as original: PHAsset) async throws -> Bool {
        let shown = try await picture(of: copy), expected = try await picture(of: original)
        // A camera set to black and white leaves a grey picture next to RAW data in colour. If Photos shows the colour, the copy would lose it.
        if ImageCompare.hasLostColour(shown, from: expected) { return false }
        if ImageCompare.isSame(shown, expected) { return true }
        // An untouched photo's copy has the camera's colours. The phone may show the RAW engine's, which are far off in dim light.
        guard let camera = try await cameraPicture(of: original) else { return false }
        return ImageCompare.isSame(shown, camera, within: 4)
    }

    /// What the camera made of an untouched RAW photo. nil once the photo was edited, because then only the edit counts.
    func cameraPicture(of asset: PHAsset) async throws -> CGImage? {
        let resources = PHAssetResource.assetResources(for: asset)
        guard !asset.hasAdjustments, !resources.contains(where: { $0.type == .fullSizePhoto }), let raw = Self.onlyDNG(in: resources)
        else { return nil }
        let folder = workFolder.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let dng = folder.appending(path: "original.dng")
        try await export(raw, to: dng)
        return try EmbeddedPreview.picture(in: dng, side: 512)
    }

    static func reason(for error: any Error) -> Journal.Reason {
        switch error {
        case PHPhotosError.networkAccessRequired: .inCloud
        case Converter.Failure.smallPicture: .smallPicture
        default: .other
        }
    }

    // MARK: - Changing

    /// Asks the system to delete these photos. The system shows its own confirmation first.
    func delete(_ ids: [String]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.everything))
        }
    }

    /// Collects photos in an album of their own, in this order.
    func fillAlbum(_ title: String, with ids: [String]) async throws {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", title)
        let known = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
        var byID: [String: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: Self.everything).enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        let ordered = ids.compactMap { byID[$0] }
        try await change {
            let request = known.flatMap { PHAssetCollectionChangeRequest(for: $0) } ?? PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
            request.addAssets(ordered as NSArray)
        }
    }

    // MARK: - Pieces

    /// Fetches skip hidden photos unless told otherwise.
    private static var everything: PHFetchOptions {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAssetSourceTypes = .typeUserLibrary
        return options
    }

    /// The user's own albums. Shared albums are left out: adding to them would publish the photo.
    private func userAlbums() -> [PHAssetCollection] {
        var albums: [PHAssetCollection] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil).enumerateObjects { album, _, _ in
            if Self.isOwn(album) { albums.append(album) }
        }
        return albums
    }

    private func albumsByPhoto() -> [String: Set<String>] {
        var albums: [String: Set<String>] = [:]
        for album in userAlbums() {
            PHAsset.fetchAssets(in: album, options: Self.everything).enumerateObjects { asset, _, _ in
                albums[asset.localIdentifier, default: []].insert(album.localIdentifier)
            }
        }
        return albums
    }

    private static func isOwn(_ album: PHAssetCollection) -> Bool {
        ![.albumCloudShared, .albumMyPhotoStream].contains(album.assetCollectionSubtype) && album.canPerform(.addContent)
    }

    private func albums(containing asset: PHAsset) -> Set<String> {
        var ids: Set<String> = []
        PHAssetCollection.fetchAssetCollectionsContaining(asset, with: .album, options: nil).enumerateObjects { album, _, _ in
            if Self.isOwn(album) { ids.insert(album.localIdentifier) }
        }
        return ids
    }

    private func asset(_ id: String) throws -> PHAsset {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: Self.everything).firstObject else { throw Failure.missing }
        return asset
    }

    private func facts(of asset: PHAsset, albums: Set<String>) -> AssetFacts {
        var facts = AssetFacts()
        facts.creationDate = asset.creationDate
        if let date = asset.creationDate { facts.utcOffset = asset.extendedMetadata.timeZone?.secondsFromGMT(for: date) }
        facts.latitude = asset.location?.coordinate.latitude
        facts.longitude = asset.location?.coordinate.longitude
        facts.isFavorite = asset.isFavorite
        facts.isHidden = asset.isHidden
        facts.albums = albums
        facts.pixelWidth = asset.pixelWidth
        facts.pixelHeight = asset.pixelHeight
        facts.caption = asset.extendedMetadata.caption
        facts.keywords = Set(asset.extendedMetadata.keywords)
        facts.rating = asset.rating.rawValue
        return facts
    }

    private static func traits(of asset: PHAsset, facts: AssetFacts, isRendered: Bool) -> Set<String> {
        var traits: Set<String> = [isRendered ? "rendered" : "untouched", "\(asset.pixelWidth)x\(asset.pixelHeight) \(isRendered)"]
        if let date = asset.creationDate { traits.insert("year \(Calendar.current.component(.year, from: date))") }
        if facts.isFavorite { traits.insert("favorite") }
        if facts.isHidden { traits.insert("hidden") }
        if facts.latitude == nil { traits.insert("no place") }
        for album in facts.albums { traits.insert("album \(album)") }
        if facts.albums.count > 1 { traits.insert("several albums") }
        return traits
    }

    /// iOS keeps an album of all RAW photos. Asking every single photo instead takes minutes in a large library.
    private static func rawPhotos(_ options: PHFetchOptions) -> PHFetchResult<PHAsset> {
        let album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumRAW, options: nil).firstObject
        return album.map { PHAsset.fetchAssets(in: $0, options: options) } ?? PHAsset.fetchAssets(with: .image, options: options)
    }

    /// The DNG of a photo that has nothing else to see or hear. A second picture, a movie or sound would be lost with the original.
    private static func onlyDNG(in resources: [PHAssetResource]) -> PHAssetResource? {
        guard isJustAPicture(resources.map { ($0.type, $0.contentType) }) else { return nil }
        return resources.first { $0.type == .photo && $0.contentType.conforms(to: .dng) }
    }

    static func isJustAPicture(_ parts: [(type: PHAssetResourceType, content: UTType)]) -> Bool {
        parts.allSatisfy { part in
            switch part.type {
            case .photo, .fullSizePhoto, .adjustmentData, .adjustmentBasePhoto: true
            case .alternatePhoto, .video, .audio, .pairedVideo, .fullSizeVideo, .fullSizePairedVideo, .adjustmentBaseVideo, .adjustmentBasePairedVideo: false
            // Later versions of iOS can add kinds, and some notes about edits have no public name.
            default: !part.content.conforms(to: .image) && !part.content.conforms(to: .audiovisualContent)
            }
        }
    }

    private func export(_ resource: PHAssetResource, to url: URL) async throws {
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let _: Bool = try await Answer.wait(seconds: 120) { done in
            PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options) { error in
                done(error.map(Result.failure) ?? .success(true))
            }
        }
    }

    private func change(_ block: @escaping @Sendable () -> Void) async throws {
        let _: Bool = try await Answer.wait(seconds: 120) { done in
            PHPhotoLibrary.shared().performChanges(block) { success, error in
                done(success ? .success(true) : .failure(error ?? Failure.notCreated))
            }
        }
    }

    func picture(of asset: PHAsset) async throws -> CGImage {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = false
        return try await Answer.wait(seconds: 60) { done in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 512, height: 512), contentMode: .aspectFit, options: options) { image, info in
                done(image?.upright.map(Result.success) ?? .failure(info?[PHImageErrorKey] as? any Error ?? Failure.noPicture))
            }
        }
    }
}

extension UIImage {
    /// The pixels the way they are meant to be seen.
    var upright: CGImage? {
        if imageOrientation == .up { return cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }
}
