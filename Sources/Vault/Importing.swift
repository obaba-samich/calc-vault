import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ImportJob {
    /// Identifier in the Photos library, when it came from there.
    var assetID: String?
    var fetch: () async throws -> ImportSource
}

struct ImportSummary: Identifiable {
    let id = UUID()
    var added = 0
    var failed = 0
    var reason: String?
    /// Originals of items that were encrypted, checked and saved.
    var originals: [String] = []
}

extension VaultStore {
    func runImport(_ jobs: [ImportJob], album: UUID? = nil) async {
        guard !jobs.isEmpty, !importer.isRunning else { return }
        importer.total = jobs.count
        importer.done = 0
        importer.cancelled = false
        UIApplication.shared.isIdleTimerDisabled = true
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }

        var result = ImportSummary()
        for job in jobs {
            if importer.cancelled { break }
            do {
                let source = try await job.fetch()
                defer { try? FileManager.default.removeItem(at: source.main.deletingLastPathComponent()) }
                try await add(source, to: album)
                result.added += 1
                if let id = job.assetID { result.originals.append(id) }
            } catch {
                result.failed += 1
                result.reason = error.localizedDescription
            }
            importer.done += 1
        }

        importer.total = 0
        UIApplication.shared.isIdleTimerDisabled = false
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }

        // Locked meanwhile: never prompt over the calculator. Ask the next time it's opened.
        if let ended = whenImportEnds {
            whenImportEnds = nil
            if UserDefaults.standard.string(forKey: Prefs.afterImport) == "keep" { result.originals = [] }
            return ended(result.failed > 0 || !result.originals.isEmpty ? result : nil)
        }

        let mode = UserDefaults.standard.string(forKey: Prefs.afterImport) ?? "ask"
        if mode == "remove", !result.originals.isEmpty { await removeOriginals(result.originals) }
        if mode != "ask" { result.originals = [] }
        if result.failed > 0 || !result.originals.isEmpty { summary = result }
    }

    func removeOriginals(_ ids: [String]) async {
        do {
            try await PhotosBridge.deleteOriginals(ids)
        } catch let error as PHPhotosError where error.code == .userCancelled {
        } catch {
            message = error.localizedDescription
        }
    }
}

/// Turns whatever the picker, Files or the clipboard hands over into plain files we own.
/// Every fetched source sits alone in its own temporary folder.
enum ImportFetch {
    private static let liveBundle = "com.apple.live-photo-bundle"

    static func job(_ provider: NSItemProvider, assetID: String? = nil) -> ImportJob {
        ImportJob(assetID: assetID) { try await fetch(provider, assetID: assetID) }
    }

    static func job(file url: URL) -> ImportJob {
        ImportJob {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return ImportSource(main: try take(url, moving: false))
        }
    }

    static func job(photo: UIImage) -> ImportJob {
        ImportJob {
            guard let data = photo.jpegData(compressionQuality: 0.95) else { throw VaultError.unsupported }
            return ImportSource(main: try write(data, name: stamp("IMG"), ext: "jpg"), created: .now)
        }
    }

    static func job(recording url: URL) -> ImportJob {
        ImportJob { ImportSource(main: try take(url, moving: true), name: stamp("VID"), created: .now) }
    }

    static func write(_ data: Data, name: String, ext: String) throws -> URL {
        let folder = Temporary.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(name).\(ext)")
        try data.write(to: url)
        return url
    }

    static func stamp(_ prefix: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd_HHmmss"
        return "\(prefix)_\(f.string(from: .now))"
    }

    private static func fetch(_ provider: NSItemProvider, assetID: String?) async throws -> ImportSource {
        let types = provider.registeredTypeIdentifiers
        let created = assetID.flatMap(creationDate)
        let name = provider.suggestedName
        if types.contains(liveBundle), let bundle = try? await load(provider, liveBundle) {
            let files = (try? FileManager.default.contentsOfDirectory(at: bundle, includingPropertiesForKeys: nil)) ?? []
            func first(_ type: UTType) -> URL? {
                files.first { UTType(filenameExtension: $0.pathExtension)?.conforms(to: type) ?? false }
            }
            if let still = first(.image), let movie = first(.movie) {
                return ImportSource(main: still, live: movie, name: name, created: created)
            }
        }
        func first(_ type: UTType) -> String? { types.first { UTType($0)?.conforms(to: type) ?? false } }
        let isLive = types.contains { $0.hasPrefix("com.apple.live-photo") }
        guard let type = isLive ? first(.image) ?? first(.movie) : first(.movie) ?? first(.image) else { throw VaultError.unsupported }
        return ImportSource(main: try await load(provider, type), name: name, created: created)
    }

    /// Only looks the date up if Photos access was already given; never asks for it.
    private static func creationDate(_ id: String) -> Date? {
        guard [.authorized, .limited].contains(PHPhotoLibrary.authorizationStatus(for: .readWrite)) else { return nil }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject?.creationDate
    }

    private static func load(_ provider: NSItemProvider, _ type: String) async throws -> URL {
        try await withCheckedThrowingContinuation { done in
            provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                // The file disappears when this block returns, so take it now.
                guard let url else { return done.resume(throwing: error ?? VaultError.unsupported) }
                done.resume(with: Result { try take(url, moving: true, type: type) })
            }
        }
    }

    private static func take(_ url: URL, moving: Bool, type: String? = nil) throws -> URL {
        let files = FileManager.default
        let folder = Temporary.folder()
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder.appendingPathComponent(url.lastPathComponent)
        if target.pathExtension.isEmpty, let ext = type.flatMap({ UTType($0)?.preferredFilenameExtension }) {
            target.appendPathExtension(ext)
        }
        if moving, (try? files.moveItem(at: url, to: target)) != nil { return target }
        try files.copyItem(at: url, to: target)
        return target
    }
}
