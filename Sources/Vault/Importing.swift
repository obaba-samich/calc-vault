import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ImportJob {
    /// Identifier in the Photos library, when it came from there.
    var assetID: String?
    /// Goes into a new album named after this folder.
    var folder: FolderScan.Folder?
    var fetch: () async throws -> ImportSource
}

struct ImportSummary: Identifiable {
    let id = UUID()
    var added = 0
    var failed = 0
    var reason: String?
    /// Originals of items that were encrypted, checked and saved.
    var originals: [String] = []
    /// Set when whole folders were imported.
    var folders: FolderResult?

    struct FolderResult {
        var albums = 0
        var skipped = 0
        var zipped = false
        var stopped = false
    }

    var isWorthShowing: Bool { failed > 0 || !originals.isEmpty || folders != nil }
}

extension VaultStore {
    func runImport(_ jobs: [ImportJob], album: UUID? = nil) async {
        guard !jobs.isEmpty else { return }
        await runImport(album: album) { _ in jobs }
    }

    /// Every folder with photos or videos directly inside it becomes its own album.
    func importFolders(_ roots: [URL]) async {
        await runImport { result in
            let scan = await Task.detached(priority: .userInitiated) { FolderScan(roots) }.value
            result.folders = .init(skipped: scan.skipped)
            result.failed = scan.failed
            result.reason = scan.reason
            return scan.files.map { ImportFetch.job(file: $0.url, folder: $0.folder, root: $0.root) }
        }
    }

    /// Files picked in Files. The folders inside a zip become albums, unless everything goes into `album`.
    func importFiles(_ urls: [URL], album: UUID? = nil) async {
        await runImport(album: album) { result in
            var jobs: [ImportJob] = []
            for url in urls {
                guard url.pathExtension.lowercased() == "zip" else { jobs.append(ImportFetch.job(file: url)); continue }
                var found = result.folders ?? .init(zipped: true)
                do {
                    let scan = try await Task.detached(priority: .userInitiated) { try ZipScan(url) }.value
                    found.skipped += scan.skipped
                    jobs += scan.files.map { ImportFetch.job($0.entry, in: scan.archive, folder: album == nil ? $0.folder : nil) }
                } catch {
                    result.failed += 1
                    result.reason = error.localizedDescription
                }
                result.folders = found
            }
            return jobs
        }
        urls.forEach(Temporary.discard)
    }

    private func runImport(album: UUID? = nil, find: (inout ImportSummary) async -> [ImportJob]) async {
        guard !importer.isRunning else { return }
        importer.isRunning = true
        importer.total = 0
        importer.done = 0
        importer.cancelled = false
        UIApplication.shared.isIdleTimerDisabled = true
        var background = UIBackgroundTaskIdentifier.invalid
        background = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }

        var result = ImportSummary()
        let jobs = await find(&result)
        importer.total = jobs.count
        var made: [URL: UUID] = [:]
        for job in jobs {
            if importer.cancelled { result.folders?.stopped = true; break }
            do {
                let source = try await job.fetch()
                defer { try? FileManager.default.removeItem(at: source.main.deletingLastPathComponent()) }
                let item = try await add(source, to: job.folder.flatMap { made[$0.url] } ?? album)
                // Made with its first item, so a folder where nothing works leaves no empty album.
                if let folder = job.folder, made[folder.url] == nil {
                    made[folder.url] = createAlbum(unusedAlbumName(folder.name), items: [item.id]).id
                    result.folders?.albums += 1
                }
                result.added += 1
                if let id = job.assetID { result.originals.append(id) }
            } catch {
                result.failed += 1
                result.reason = error.localizedDescription
            }
            importer.done += 1
        }

        importer.isRunning = false
        UIApplication.shared.isIdleTimerDisabled = false
        defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }

        // Locked meanwhile: never prompt over the calculator. Ask the next time it's opened.
        if let ended = whenImportEnds {
            whenImportEnds = nil
            if UserDefaults.standard.string(forKey: Prefs.afterImport) == "keep" { result.originals = [] }
            return ended(result.isWorthShowing ? result : nil)
        }

        let mode = UserDefaults.standard.string(forKey: Prefs.afterImport) ?? "ask"
        if mode == "remove", !result.originals.isEmpty { await removeOriginals(result.originals) }
        if mode != "ask" { result.originals = [] }
        if result.isWorthShowing { summary = result }
    }

    private func unusedAlbumName(_ name: String) -> String {
        let taken = Set(albums.map(\.name))
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name) (\($0))" }.first { !taken.contains($0) }!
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

    static func job(file url: URL, folder: FolderScan.Folder? = nil, root: URL? = nil) -> ImportJob {
        ImportJob(folder: folder) {
            if Temporary.owns(url) { return ImportSource(main: try take(url, moving: true)) }
            let owner = root ?? url
            let scoped = owner.startAccessingSecurityScopedResource()
            defer { if scoped { owner.stopAccessingSecurityScopedResource() } }
            return ImportSource(main: try NSFileCoordinator().read(url) { try take($0, moving: false) })
        }
    }

    static func job(_ entry: ZipArchive.Entry, in archive: ZipArchive, folder: FolderScan.Folder?) -> ImportJob {
        ImportJob(folder: folder) {
            let work = Temporary.folder()
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let target = work.appendingPathComponent((entry.path as NSString).lastPathComponent)
            do { try archive.extract(entry, to: target) } catch {
                try? FileManager.default.removeItem(at: work)
                throw error
            }
            return ImportSource(main: target)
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
