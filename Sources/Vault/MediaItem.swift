import CryptoKit
import Foundation

struct MediaItem: Identifiable, Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case photo, video, live, gif }

    let id: UUID
    var kind: Kind
    var name: String
    var ext: String
    /// File extension of the moving part of a Live Photo.
    var liveExt: String?
    var width: Int
    var height: Int
    var duration: Double
    var created: Date
    var added: Date
    var bytes: Int64
    var favorite = false
    var deletedAt: Date?
    var caption = ""
    // Added later. They must stay optional, or libraries saved by older versions couldn't be read.
    /// Where a long video was left.
    var resumeAt: Double?
    /// Words found in a photo. Empty when there are none, nil when it hasn't been looked at.
    var text: String?

    var isVideo: Bool { kind == .video }
    var aspect: CGFloat { width > 0 && height > 0 ? CGFloat(width) / CGFloat(height) : 1 }
    var fileName: String { "\(name).\(ext)" }

    var durationText: String { Self.clock(duration) }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let s = Int(max(0, seconds).rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct Album: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var itemIDs: [UUID] = []
    var coverID: UUID?
}

struct VaultIndex: Codable, Sendable {
    var version = 1
    var items: [MediaItem] = []
    var albums: [Album] = []
}

/// The encrypted files of one library. Plain value, usable from any thread.
struct BlobStore: Sendable {
    enum Part: String, Sendable { case main = "m", thumb = "t", live = "l" }

    let folder: URL
    let key: SymmetricKey

    func url(_ id: UUID, _ part: Part) -> URL { folder.appendingPathComponent("\(id.uuidString).\(part.rawValue)") }
    func reader(_ id: UUID, _ part: Part) throws -> SealedReader { try SealedReader(url: url(id, part), key: key) }
    func data(_ id: UUID, _ part: Part) throws -> Data { try reader(id, part).all() }

    func delete(_ id: UUID) {
        for part in [Part.main, .thumb, .live] { try? FileManager.default.removeItem(at: url(id, part)) }
    }

    /// Decrypts an item into its own temporary folder, for sharing or saving to Photos.
    func export(_ item: MediaItem) throws -> (main: URL, live: URL?) {
        let folder = Temporary.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safe = item.name.replacingOccurrences(of: "/", with: "-")
        let main = folder.appendingPathComponent("\(safe).\(item.ext)")
        try reader(item.id, .main).write(to: main)
        guard item.kind == .live, let ext = item.liveExt else { return (main, nil) }
        let live = folder.appendingPathComponent("\(safe).\(ext)")
        try reader(item.id, .live).write(to: live)
        return (main, live)
    }
}

/// Short-lived plain files. Wiped at launch and whenever the library locks.
enum Temporary {
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("work", isDirectory: true) }
    static func folder() -> URL { root.appendingPathComponent(UUID().uuidString, isDirectory: true) }

    /// Where iOS puts copies of files picked in Files.
    private static var inboxes: [URL] {
        let files = FileManager.default
        return ((try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasSuffix("-Inbox") }
    }

    /// True only for the app's own throwaway copies. Anything else is the person's file and must never be moved or deleted.
    static func owns(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        return ([root] + inboxes).contains { path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    static func discard(_ url: URL) { if owns(url) { try? FileManager.default.removeItem(at: url) } }
    static func wipe() { ([root] + inboxes).forEach { try? FileManager.default.removeItem(at: $0) } }
}
