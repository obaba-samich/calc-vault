import Foundation

/// The app's own folder in Files (On My iPhone › Calculator). iOS only lists it while something is in it, so it shows
/// up when the person turns it on, which makes an "Import" folder inside. It's part of the app, so whatever is put there can be
/// read no matter how the app was signed. Nothing hidden is ever stored in it.
enum DropFolder {
    static var url: URL { URL.documentsDirectory }

    private static func inbox(_ folder: URL) -> URL { folder.appendingPathComponent("Import", isDirectory: true) }

    static var isShown: Bool { FileManager.default.fileExists(atPath: inbox(url).path) }

    /// Turning it off leaves it there if something is still inside.
    static func show(_ on: Bool) {
        if on { try? FileManager.default.createDirectory(at: inbox(url), withIntermediateDirectories: true) } else { prune(inbox(url)) }
    }

    static func contents(_ folder: URL = url) -> [URL] {
        let inbox = inbox(folder)
        let inside = [folder, inbox].flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
        }.filter { $0.standardizedFileURL.path != inbox.standardizedFileURL.path }
        return inside.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// How many photos, videos and zips are waiting.
    static func waiting(_ folder: URL = url) -> Int {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        var count = 0
        while let file = walker?.nextObject() as? URL {
            if FolderScan.isMedia(file.pathExtension) || file.pathExtension.lowercased() == "zip" { count += 1 }
        }
        return count
    }

    /// Removes a folder, and the folders in it, if no files are left inside.
    static func prune(_ folder: URL) {
        let files = FileManager.default
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return }
        (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]))?.forEach(prune)
        let left = (try? files.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
        if left.allSatisfy({ $0 == ".DS_Store" }) { try? files.removeItem(at: folder) }
    }
}
