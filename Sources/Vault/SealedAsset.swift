import AVFoundation
import UniformTypeIdentifiers

/// Feeds AVPlayer straight from the encrypted file: whatever byte range it asks for is
/// decrypted in memory, so videos start instantly and nothing plain touches the disk.
final class SealedAssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let queue = DispatchQueue(label: "video.requests")
    private static let work = DispatchQueue(label: "video.decrypt", qos: .userInitiated, attributes: .concurrent)
    private static var associated = 0

    private let reader: SealedReader
    private let type: String

    private init(reader: SealedReader, type: String) {
        self.reader = reader
        self.type = type
    }

    static func asset(blobs: BlobStore, id: UUID, part: BlobStore.Part, ext: String) throws -> AVURLAsset {
        let type = UTType(filenameExtension: ext) ?? .quickTimeMovie
        let loader = SealedAssetLoader(reader: try blobs.reader(id, part), type: type.identifier)
        let asset = AVURLAsset(url: URL(string: "sealed://item/\(id.uuidString).\(ext)")!)
        asset.resourceLoader.setDelegate(loader, queue: queue)
        // The asset only keeps a weak reference to its delegate.
        objc_setAssociatedObject(asset, &associated, loader, .OBJC_ASSOCIATION_RETAIN)
        return asset
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let info = request.contentInformationRequest {
            info.contentType = type
            info.contentLength = Int64(reader.length)
            info.isByteRangeAccessSupported = true
            info.isEntireLengthAvailableOnDemand = true
        }
        guard let data = request.dataRequest else {
            request.finishLoading()
            return true
        }
        Self.work.async { [reader] in
            var offset = Int(data.requestedOffset)
            let end = data.requestsAllDataToEndOfResource ? reader.length
                                                          : min(reader.length, offset + data.requestedLength)
            do {
                while offset < end {
                    if request.isCancelled { return }
                    try autoreleasepool {
                        let chunk = try reader.read(offset: offset, count: min(SealedFile.blockSize, end - offset))
                        data.respond(with: chunk)
                        offset += chunk.count
                    }
                }
                if !request.isCancelled { request.finishLoading() }
            } catch {
                if !request.isCancelled { request.finishLoading(with: error) }
            }
        }
        return true
    }
}
