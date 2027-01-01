import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A plain file waiting to be encrypted.
struct ImportSource: Sendable {
    var main: URL
    var live: URL?
    var name: String?
    var created: Date?
}

@MainActor @Observable
final class ImportProgress {
    var isRunning = false
    var title = "Hiding"
    /// 0 while folders are still being looked through.
    var total = 0
    var done = 0
    var cancelled = false
}

enum Ingest {
    private struct Info {
        var width = 0, height = 0, duration = 0.0
        var created: Date?
        var animated = false
        var thumb: Data
    }

    static func run(_ source: ImportSource, into blobs: BlobStore) async throws -> MediaItem {
        let type = UTType(filenameExtension: source.main.pathExtension) ?? .data
        let isVideo = type.conforms(to: .audiovisualContent)
        guard isVideo || type.conforms(to: .image) else { throw VaultError.unsupported }
        let info = isVideo ? try await video(source.main) : try image(source.main)

        let id = UUID()
        do {
            try SealedFile.seal(source.main, to: blobs.url(id, .main), key: blobs.key)
            try SealedFile.seal(info.thumb, to: blobs.url(id, .thumb), key: blobs.key)
            if let live = source.live { try SealedFile.seal(live, to: blobs.url(id, .live), key: blobs.key) }
        } catch {
            blobs.delete(id)
            throw error
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.main.path)
        let size = [source.main, source.live].compactMap { $0 }.reduce(Int64(0)) { sum, url in
            sum + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return MediaItem(
            id: id,
            kind: isVideo ? .video : source.live != nil ? .live : info.animated ? .gif : .photo,
            name: source.name ?? source.main.deletingPathExtension().lastPathComponent,
            ext: source.main.pathExtension.lowercased(),
            liveExt: source.live?.pathExtension.lowercased(),
            width: info.width, height: info.height, duration: info.duration,
            created: source.created ?? info.created ?? attributes?[.modificationDate] as? Date ?? .now,
            added: .now, bytes: size)
    }

    // MARK: Photos

    private static func image(_ url: URL) throws -> Info {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
              let thumb = thumbnail(source) else { throw VaultError.unsupported }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let p = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        var width = p[kCGImagePropertyPixelWidth] as? Int ?? thumb.width
        var height = p[kCGImagePropertyPixelHeight] as? Int ?? thumb.height
        if let turn = p[kCGImagePropertyOrientation] as? Int, turn >= 5 { swap(&width, &height) }
        let exif = p[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let tiff = p[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let taken = exif?[kCGImagePropertyExifDateTimeOriginal] as? String ?? tiff?[kCGImagePropertyTIFFDateTime] as? String
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let animated = CGImageSourceGetCount(source) > 1 && [UTType.gif, .webP, .png].contains { type?.conforms(to: $0) ?? false }
        return Info(width: width, height: height,
                    created: taken.flatMap { date($0, offset: exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String) },
                    animated: animated, thumb: try jpeg(thumb))
    }

    private static func date(_ text: String, offset: String?) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let offset {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssZZZZZ"
            if let date = formatter.date(from: text + offset) { return date }
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: text)
    }

    private static func thumbnail(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640,
        ] as CFDictionary)
    }

    private static func jpeg(_ image: CGImage) throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: image.width, height: image.height)
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: Videos

    private static func video(_ url: URL) async throws -> Info {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VaultError.unsupported }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let duration = try await asset.load(.duration).seconds
        let size = CGRect(origin: .zero, size: natural).applying(transform).size
        let made = try? await asset.load(.creationDate)?.load(.dateValue)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        let frame = try await generator.image(at: .zero).image
        return Info(width: Int(abs(size.width)), height: Int(abs(size.height)),
                    duration: duration.isFinite ? duration : 0, created: made, thumb: try jpeg(frame))
    }
}
