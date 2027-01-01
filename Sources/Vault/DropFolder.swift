import Foundation

/// The app's own folder in Files (On My iPhone › Calculator). It's part of the app, so whatever is put there can be
/// read no matter how the app was signed. Nothing hidden is ever stored in it.
enum DropFolder {
    static var url: URL { URL.documentsDirectory }

    static func contents(_ folder: URL = url) -> [URL] {
        let inside = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                                   options: .skipsHiddenFiles)) ?? []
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
