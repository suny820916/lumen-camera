import AVFoundation
import ImageIO
import Photos
import UniformTypeIdentifiers
import UIKit

/// Saves to the Photos library and encodes processed images with metadata.
enum PhotoLibrary {
    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        return status == .authorized || status == .limited
    }

    /// Saves a processed image (HEIC/JPEG data) with an optional RAW (DNG) companion,
    /// which Photos shows as a RAW + HEIC pair.
    static func save(photo: Data, uti: UTType, raw: Data? = nil) async throws {
        guard await requestAccess() else { throw CameraError.captureFailed("Allow Lumen to add photos in Settings › Privacy › Photos") }
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            id = req.placeholderForCreatedAsset?.localIdentifier
            let o = PHAssetResourceCreationOptions()
            o.uniformTypeIdentifier = uti.identifier
            req.addResource(with: .photo, data: photo, options: o)
            if let raw {
                let ro = PHAssetResourceCreationOptions()
                ro.uniformTypeIdentifier = "com.adobe.raw-image"
                req.addResource(with: .alternatePhoto, data: raw, options: ro)
            }
        }
        if let id { LumenAssets.add(id) }
    }

    /// Saves a sports burst in one Photos transaction so library writes don't slow capture.
    static func saveBurst(_ photos: [(data: Data, uti: UTType)]) async throws -> [String] {
        guard !photos.isEmpty else { return [] }
        guard await requestAccess() else {
            throw CameraError.captureFailed("Allow Lumen to add photos in Settings › Privacy › Photos")
        }
        var ids: [String] = []
        try await PHPhotoLibrary.shared().performChanges {
            for item in photos {
                let req = PHAssetCreationRequest.forAsset()
                if let id = req.placeholderForCreatedAsset?.localIdentifier { ids.append(id) }
                let o = PHAssetResourceCreationOptions()
                o.uniformTypeIdentifier = item.uti.identifier
                req.addResource(with: .photo, data: item.data, options: o)
            }
        }
        for id in ids.reversed() { LumenAssets.add(id) }
        return ids
    }

    static func saveVideo(_ url: URL) async throws {
        guard await requestAccess() else { throw CameraError.captureFailed("Allow Lumen to add videos in Settings › Privacy › Photos") }
        var id: String?
        try await PHPhotoLibrary.shared().performChanges {
            let o = PHAssetResourceCreationOptions()
            o.shouldMoveFile = true  // ProRes files can be many GB: move, don't copy
            let req = PHAssetCreationRequest.forAsset()
            id = req.placeholderForCreatedAsset?.localIdentifier
            req.addResource(with: .video, fileURL: url, options: o)
        }
        if let id { LumenAssets.add(id) }
    }

    /// HEIC (JPEG fallback) with orientation, EXIF and TIFF metadata.
    static func encode(_ image: CGImage, orientation: UInt32, exif: [String: Any], tiff: [String: Any], quality: Double) -> (Data, UTType)? {
        for type in [UTType.heic, UTType.jpeg] {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { continue }
            let props: [String: Any] = [
                kCGImagePropertyOrientation as String: orientation,
                kCGImageDestinationLossyCompressionQuality as String: quality,
                kCGImagePropertyExifDictionary as String: exif,
                kCGImagePropertyTIFFDictionary as String: tiff,
            ]
            CGImageDestinationAddImage(dest, image, props as CFDictionary)
            if CGImageDestinationFinalize(dest) { return (data as Data, type) }
        }
        return nil
    }

    /// First frame of a recorded movie, for the gallery thumbnail.
    static func videoThumbnail(_ url: URL) async -> UIImage? {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 512, height: 512)
        guard let cg = try? await gen.image(at: .zero).image else { return nil }
        return UIImage(cgImage: cg)
    }
}


/// Local, non-destructive labels for SAGI SPORTS BEST selections.
/// Photos are never deleted by the ranking engine; BEST/PICK only guides the operator.
enum SportsBestStore {
    private static let key = "sagiSportsBestLabels"
    private static let maxEntries = 1200

    static func mark(assetIDs: [String], bestIndex: Int, pickIndices: [Int]) {
        guard !assetIDs.isEmpty else { return }
        var labels = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]

        for (i, id) in assetIDs.enumerated() {
            labels.removeValue(forKey: id)
            if i == bestIndex {
                labels[id] = "BEST"
            } else if pickIndices.contains(i) {
                labels[id] = "PICK"
            }
        }

        if labels.count > maxEntries {
            let alive = Set(LumenAssets.ids.prefix(maxEntries))
            labels = labels.filter { alive.contains($0.key) }
        }
        UserDefaults.standard.set(labels, forKey: key)
    }

    static func badge(for assetID: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[assetID]
    }

    static func remove(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        var labels = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        for id in ids { labels.removeValue(forKey: id) }
        UserDefaults.standard.set(labels, forKey: key)
    }
}

/// The library items Lumen created, newest first (the in-app gallery shows only these).
enum LumenAssets {
    private static let key = "lumenAssets"

    static var ids: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ id: String) {
        var list = ids.filter { $0 != id }
        list.insert(id, at: 0)
        UserDefaults.standard.set(Array(list.prefix(5000)), forKey: key)
    }

    static func remove(_ removed: Set<String>) {
        UserDefaults.standard.set(ids.filter { !removed.contains($0) }, forKey: key)
        SportsBestStore.remove(removed)
    }

    /// Asks for read access (needed to show items again); Limited access still includes
    /// everything Lumen saved.
    static func authorize() async -> PHAuthorizationStatus {
        let s = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if s == .notDetermined { return await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        return s
    }

    /// Lumen's assets that still exist, newest first; ids of deleted ones are dropped.
    static func fetch() -> [PHAsset] {
        let list = ids
        guard !list.isEmpty else { return [] }
        let r = PHAsset.fetchAssets(withLocalIdentifiers: list, options: nil)
        var byID: [String: PHAsset] = [:]
        r.enumerateObjects { a, _, _ in byID[a.localIdentifier] = a }
        let alive = list.compactMap { byID[$0] }
        if alive.count < list.count, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized {
            UserDefaults.standard.set(alive.map(\.localIdentifier), forKey: key)
        }
        return alive.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
    }
}

extension LumenAssets {
    /// UI tests only (launch argument -uitest-seed-gallery): saves three generated images
    /// through the normal save path, so the gallery has Lumen items in the Simulator.
    static func seedForUITestIfAsked() async {
        guard ProcessInfo.processInfo.arguments.contains("-uitest-seed-gallery"), ids.isEmpty else { return }
        for i in 0..<3 {
            let size = CGSize(width: 1200, height: 1600)
            let img = UIGraphicsImageRenderer(size: size).image { ctx in
                let hue = CGFloat(i) / 3
                UIColor(hue: hue, saturation: 0.55, brightness: 0.9, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                UIColor(hue: hue + 0.15, saturation: 0.6, brightness: 0.5, alpha: 1).setFill()
                ctx.cgContext.fillEllipse(in: CGRect(x: 300, y: 500, width: 600, height: 600))
            }
            guard let cg = img.cgImage,
                  let enc = PhotoLibrary.encode(cg, orientation: 1, exif: [kCGImagePropertyExifUserComment as String: "UI test image \(i + 1)"],
                                                tiff: [kCGImagePropertyTIFFSoftware as String: "Lumen Camera UI test"], quality: 0.9)
            else { continue }
            do { try await PhotoLibrary.save(photo: enc.0, uti: enc.1) } catch { NSLog("LumenUITest seed failed: \(error)") }
        }
    }
}
