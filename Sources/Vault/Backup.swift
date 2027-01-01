import CryptoKit
import Foundation

/// One file holding a whole library, for keeping somewhere else or moving to another phone.
///
/// The photos and videos go in exactly as they are stored, still encrypted with the library's key. That key is
/// locked with the backup's own password, so a backup doesn't need the app's code and the code isn't weakened by it.
///
/// Layout: "CVBK", version (4), header size (4), header as JSON, then parts: name size (2), name, size (8), bytes.
/// The first part is the sealed index and the last one is called "end".
enum Backup {
    static let magic = Data("CVBK".utf8)
    static let rounds = 600_000

    struct Header: Codable {
        var id: UUID
        var salt: Data
        var rounds: Int
        var wrappedKey: Data
    }

    static func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    static func number(_ data: Data) -> UInt64 { data.reversed().reduce(0) { $0 << 8 | UInt64($1) } }

    static func parts(of item: MediaItem) -> [BlobStore.Part] { item.kind == .live ? [.main, .thumb, .live] : [.main, .thumb] }
}

final class BackupWriter: @unchecked Sendable {
    private let output: FileHandle
    private let blobs: BlobStore

    init(_ url: URL, index: VaultIndex, blobs: BlobStore, password: String) throws {
        self.blobs = blobs
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw VaultError.saveFailed }
        output = try FileHandle(forWritingTo: url)
        let id = UUID(), salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let outer = Passcodes.derive(password, salt: salt, rounds: Backup.rounds)
        guard let wrapped = try AES.GCM.seal(blobs.key.withUnsafeBytes { Data($0) }, using: outer, authenticating: Data(id.uuidString.utf8)).combined,
              let sealed = try AES.GCM.seal(JSONEncoder().encode(index), using: blobs.key).combined else { throw VaultError.saveFailed }
        let header = try JSONEncoder().encode(Backup.Header(id: id, salt: salt, rounds: Backup.rounds, wrappedKey: wrapped))
        try output.write(contentsOf: Backup.magic + Backup.bytes(UInt32(1)) + Backup.bytes(UInt32(header.count)) + header)
        try start("index", size: UInt64(sealed.count))
        try output.write(contentsOf: sealed)
    }

    private func start(_ name: String, size: UInt64) throws {
        try output.write(contentsOf: Backup.bytes(UInt16(name.utf8.count)) + Data(name.utf8) + Backup.bytes(size))
    }

    func add(_ item: MediaItem) throws {
        for part in Backup.parts(of: item) {
            let url = blobs.url(item.id, part)
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let size = try input.seekToEnd()
            try input.seek(toOffset: 0)
            try start(url.lastPathComponent, size: size)
            var copied: UInt64 = 0
            while try autoreleasepool(invoking: {
                guard let data = try input.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                try output.write(contentsOf: data)
                copied += UInt64(data.count)
                return true
            }) {}
            guard copied == size else { throw VaultError.shortRead }
        }
    }

    func finish() throws {
        try start("end", size: 0)
        try output.synchronize()
        try output.close()
    }
}

final class BackupReader: @unchecked Sendable {
    let index: VaultIndex
    private let url: URL
    private let key: SymmetricKey
    private let parts: [String: Range<UInt64>]

    init(_ url: URL, password: String) throws {
        self.url = url
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let end = try input.seekToEnd()
        try input.seek(toOffset: 0)
        func read(_ count: Int) throws -> Data {
            guard let data = try input.read(upToCount: count), data.count == count else { throw VaultError.damaged }
            return data
        }
        guard try read(4) == Backup.magic, Backup.number(try read(4)) == 1 else { throw VaultError.unsupported }
        let size = Int(Backup.number(try read(4)))
        guard size < 1 << 16, let header = try? JSONDecoder().decode(Backup.Header.self, from: try read(size)),
              (1...10_000_000).contains(header.rounds) else { throw VaultError.damaged }
        let outer = Passcodes.derive(password, salt: header.salt, rounds: header.rounds)
        guard let raw = try? AES.GCM.open(AES.GCM.SealedBox(combined: header.wrappedKey), using: outer, authenticating: Data(header.id.uuidString.utf8))
        else { throw VaultError.wrongPassword }
        key = SymmetricKey(data: raw)

        // A backup that was cut off still gives back everything before the cut.
        var found: [String: Range<UInt64>] = [:]
        while let length = try? read(2), let name = try? read(Int(Backup.number(length))), let size = try? read(8) {
            let start = try input.offset(), count = Backup.number(size)
            guard count <= end - start else { break }
            found[String(decoding: name, as: UTF8.self)] = start..<(start + count)
            try input.seek(toOffset: start + count)
        }
        parts = found
        guard let place = found["index"] else { throw VaultError.damaged }
        try input.seek(toOffset: place.lowerBound)
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: try read(Int(place.count))), using: key)
        index = try JSONDecoder().decode(VaultIndex.self, from: plain)
    }

    /// Checks one item's files and encrypts them again for another library.
    func copy(_ item: MediaItem, into blobs: BlobStore) throws {
        do {
            for part in Backup.parts(of: item) {
                let target = blobs.url(item.id, part)
                guard let place = parts[target.lastPathComponent] else { throw VaultError.damaged }
                try SealedFile.reseal(SealedReader(url: url, key: key, within: place), to: target, key: blobs.key)
            }
        } catch {
            blobs.delete(item.id)
            throw error
        }
    }
}

extension VaultStore {
    /// Writes a backup to a temporary file. Returns nil if it was stopped or didn't work.
    func backUp(password: String) async -> URL? {
        guard !importer.isRunning else { return nil }
        let items = library, ids = Set(items.map(\.id)), blobs = blobs
        let kept = VaultIndex(items: items, albums: albums.map { album in
            var album = album
            album.itemIDs.removeAll { !ids.contains($0) }
            return album
        })
        let folder = Temporary.folder()
        let day = Date.now.formatted(.iso8601.year().month().day())
        let url = folder.appendingPathComponent("Calculator \(day).backup")
        let result: Result<URL?, Error> = await whileBusy("Backing up") {
            do {
                let needed = items.reduce(Int64(50 << 20)) { $0 + $1.bytes }
                let free = try URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage ?? .max
                // The simulator reports 0.
                if free > 0, free < needed { throw VaultError.noSpace(needed) }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let writer = try await Task.detached(priority: .userInitiated) {
                    try BackupWriter(url, index: kept, blobs: blobs, password: password)
                }.value
                importer.total = items.count
                for item in items {
                    if importer.cancelled { return .success(nil) }
                    try await Task.detached(priority: .userInitiated) { try writer.add(item) }.value
                    importer.done += 1
                }
                try writer.finish()
                return .success(url)
            } catch { return .failure(error) }
        }
        let locked = whenImportEnds
        whenImportEnds = nil
        locked?(nil)
        if locked == nil, case .success(let url?) = result { return url }
        try? FileManager.default.removeItem(at: folder)
        if case .failure(let error) = result { message = error.localizedDescription }
        return nil
    }

    /// Adds what's in a backup to this library. Nothing that's already here is changed or removed.
    func restore(_ backup: BackupReader) async {
        guard !importer.isRunning else { return }
        var result = ImportSummary()
        result.restored = true
        await whileBusy("Restoring") {
            importer.total = backup.index.items.count
            for item in backup.index.items {
                if importer.cancelled { result.reason = "Stopped before the end."; break }
                if let here = self.item(item.id) {
                    if here.deletedAt != nil { restore([item.id]) }
                    result.copies += 1
                } else {
                    do { try await bringBack(item, from: backup); result.added += 1 } catch {
                        result.failed += 1
                        result.reason = error.localizedDescription
                    }
                }
                importer.done += 1
            }
            mergeAlbums(backup.index.albums)
        }
        if let ended = whenImportEnds {
            whenImportEnds = nil
            ended(result)
        } else { summary = result }
    }
}
