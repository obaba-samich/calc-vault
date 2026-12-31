import Foundation
import UniformTypeIdentifiers

/// The photos and videos inside folders picked from Files, subfolders included.
struct FolderScan: Sendable {
    struct Folder: Sendable {
        var url: URL
        var name: String
    }

    struct File: Sendable {
        var url: URL
        /// The folder the file sits in, which becomes an album.
        var folder: Folder
        /// The folder that was picked. Access to the file goes through it.
        var root: URL
    }

    var files: [File] = []
    /// Files that aren't photos or videos.
    var skipped = 0
    /// Folders that couldn't be read.
    var failed = 0
    var reason: String?

    init(_ roots: [URL]) {
        for root in roots {
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }
            do {
                // Metadata only: files that are still in iCloud are downloaded one at a time, when their turn comes.
                try NSFileCoordinator().read(root, options: .immediatelyAvailableMetadataOnly) { list($0, root: root) }
            } catch { note(error) }
        }
    }

    private mutating func note(_ error: Error) {
        failed += 1
        reason = error.localizedDescription
    }

    private mutating func list(_ top: URL, root: URL) {
        var errors: [Error] = []
        let walker = FileManager.default.enumerator(
            at: top, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey], options: .skipsPackageDescendants,
            errorHandler: { _, error in errors.append(error); return true })
        var found: [URL: [URL]] = [:]
        while var url = walker?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let name = url.lastPathComponent
            if name.hasPrefix(".") {
                if values?.isDirectory == true { walker?.skipDescendants(); continue }
                // ".Photo.jpg.icloud" stands in for a Photo.jpg that hasn't been downloaded yet.
                guard name.hasSuffix(".icloud") else { continue }
                url = url.deletingLastPathComponent().appendingPathComponent(String(name.dropFirst().dropLast(7)))
            } else if values?.isDirectory == true {
                if values?.isPackage == true { skipped += 1 }
                continue
            }
            if Self.isMedia(url.pathExtension) { found[url.deletingLastPathComponent(), default: []].append(url) } else { skipped += 1 }
        }
        errors.forEach { note($0) }

        func ordered(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        for (url, inside) in found.sorted(by: { ordered($0.key.path, $1.key.path) }) {
            let name = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName ?? url.lastPathComponent
            let folder = Folder(url: url, name: name)
            files += inside.sorted { ordered($0.lastPathComponent, $1.lastPathComponent) }
                .map { File(url: $0, folder: folder, root: root) }
        }
    }

    static func isMedia(_ pathExtension: String) -> Bool {
        guard let type = UTType(filenameExtension: pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .audiovisualContent) && !type.conforms(to: .audio)
    }
}

extension NSFileCoordinator {
    /// Reads a file or folder that another app or iCloud may own. Downloads it first if needed.
    func read<T>(_ url: URL, options: ReadingOptions = [], _ body: (URL) throws -> T) throws -> T {
        var refused: NSError?
        var result: Result<T, Error>?
        coordinate(readingItemAt: url, options: options, error: &refused) { real in result = Result { try body(real) } }
        guard let result else { throw refused ?? CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
