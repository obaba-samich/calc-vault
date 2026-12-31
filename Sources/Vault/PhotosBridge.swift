import Photos
import UIKit

/// Talks to the system Photos library: saving items back, and removing originals after import.
enum PhotosBridge {
    static func save(_ items: [MediaItem], from blobs: BlobStore) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Denied() }
        for item in items {
            let files = try await Task.detached { try blobs.export(item) }.value
            defer { try? FileManager.default.removeItem(at: files.main.deletingLastPathComponent()) }
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.creationDate = item.created
                request.isFavorite = item.favorite
                request.addResource(with: item.isVideo ? .video : .photo, fileURL: files.main, options: nil)
                if let live = files.live { request.addResource(with: .pairedVideo, fileURL: live, options: nil) }
            }
        }
    }

    /// iOS shows its own confirmation before anything is removed.
    static func deleteOriginals(_ identifiers: [String]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { throw Denied() }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        guard assets.count > 0 else { throw NotVisible() }
        try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets) }
    }

    struct Denied: LocalizedError {
        var errorDescription: String? { "Photos access is off. You can turn it on in Settings › Apps › Calculator › Photos." }
    }

    struct NotVisible: LocalizedError {
        var errorDescription: String? { "iOS only lets the app remove originals with Full Access to Photos. Change it in Settings › Apps › Calculator › Photos, or delete them in Photos yourself." }
    }
}
