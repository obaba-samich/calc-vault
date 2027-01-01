import CryptoKit
import SwiftUI

@MainActor @Observable
final class VaultStore {
    static let trashDays = 30

    let vault: UnlockedVault
    let blobs: BlobStore

    /// Everything that isn't in Recently Deleted, newest first.
    private(set) var library: [MediaItem] = []
    private(set) var trash: [MediaItem] = []
    private(set) var albums: [Album] = []
    /// Bumped on every change, for views that keep their own list of items.
    private(set) var revision = 0
    var message: String?

    let importer = ImportProgress()
    var summary: ImportSummary?
    /// Set while the library is locked but still importing.
    @ObservationIgnored var whenImportEnds: ((ImportSummary?) -> Void)?

    @ObservationIgnored private var byID: [UUID: MediaItem] = [:]
    @ObservationIgnored private let thumbs = NSCache<NSUUID, UIImage>()
    /// One queue for every library, so an index is never read while an older write is pending.
    nonisolated private static let disk = DispatchQueue(label: "index", qos: .userInitiated)

    // MARK: Opening

    private init(vault: UnlockedVault, index: VaultIndex) {
        self.vault = vault
        blobs = BlobStore(folder: Passcodes.folder(vault.record.id), key: vault.key)
        thumbs.totalCostLimit = 120 << 20
        byID = Dictionary(index.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        albums = index.albums
        rebuild()
        purgeExpired()
    }

    static func open(_ vault: UnlockedVault) async throws -> VaultStore {
        let index: VaultIndex = try await withCheckedThrowingContinuation { done in
            disk.async { done.resume(with: Result { try readIndex(vault) }) }
        }
        return VaultStore(vault: vault, index: index)
    }

    nonisolated private static func readIndex(_ vault: UnlockedVault) throws -> VaultIndex {
        let files = FileManager.default
        let folder = Passcodes.folder(vault.record.id)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let current = folder.appendingPathComponent("index"), backup = folder.appendingPathComponent("index.old")
        for url in [current, backup] {
            if let sealed = try? Data(contentsOf: url),
               let plain = try? AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: vault.key),
               let index = try? JSONDecoder().decode(VaultIndex.self, from: plain) {
                // Recovered from the backup: put it back in place, or the next save would back up the damaged file.
                if url == backup { try sealed.write(to: current, options: .atomic) }
                return index
            }
        }
        // An index that exists but can't be read must never be replaced by an empty one.
        if files.fileExists(atPath: current.path) || files.fileExists(atPath: backup.path) { throw VaultError.damaged }
        return VaultIndex()
    }

    nonisolated private static func writeIndex(_ index: VaultIndex, _ vault: UnlockedVault) throws {
        let files = FileManager.default
        let folder = Passcodes.folder(vault.record.id)
        guard files.fileExists(atPath: folder.path) else { return } // library was erased
        let current = folder.appendingPathComponent("index"), backup = folder.appendingPathComponent("index.old")
        guard let sealed = try AES.GCM.seal(JSONEncoder().encode(index), using: vault.key).combined else { throw VaultError.saveFailed }
        if files.fileExists(atPath: current.path) {
            try? files.removeItem(at: backup)
            try? files.copyItem(at: current, to: backup)
        }
        try sealed.write(to: current, options: .atomic)
    }

    private var index: VaultIndex { VaultIndex(items: Array(byID.values), albums: albums) }

    /// Saves in the background. After the save works, deletes the files of `removing`.
    private func save(removing: [UUID] = []) {
        let snapshot = index, vault = vault, blobs = blobs
        Self.disk.async { [weak self] in
            do {
                try Self.writeIndex(snapshot, vault)
                removing.forEach(blobs.delete)
            } catch {
                Task { @MainActor in self?.message = "Couldn't save changes: \(error.localizedDescription)" }
            }
        }
    }

    private func saveNow() async throws {
        let snapshot = index, vault = vault
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            Self.disk.async { done.resume(with: Result { try Self.writeIndex(snapshot, vault) }) }
        }
    }

    private func rebuild() {
        let sorted = byID.values.sorted { ($0.created, $0.id.uuidString) > ($1.created, $1.id.uuidString) }
        library = sorted.filter { $0.deletedAt == nil }
        trash = sorted.filter { $0.deletedAt != nil }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        revision += 1
    }

    // MARK: Reading

    func item(_ id: UUID) -> MediaItem? { byID[id] }
    var totalBytes: Int64 { byID.values.reduce(0) { $0 + $1.bytes } }

    func items(in album: Album) -> [MediaItem] {
        album.itemIDs.compactMap { byID[$0] }.filter { $0.deletedAt == nil }
    }

    func cover(of album: Album) -> MediaItem? {
        let shown = items(in: album)
        return shown.first { $0.id == album.coverID } ?? shown.last
    }

    func cachedThumb(_ id: UUID) -> UIImage? { thumbs.object(forKey: id as NSUUID) }

    func thumb(_ id: UUID) async -> UIImage? {
        if let hit = cachedThumb(id) { return hit }
        let blobs = blobs
        let image = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let data = try? blobs.data(id, .thumb), let image = UIImage(data: data) else { return nil }
            return image.preparingForDisplay() ?? image
        }.value
        if let image {
            thumbs.setObject(image, forKey: id as NSUUID, cost: Int(image.size.width * image.size.height * 4))
        }
        return image
    }

    // MARK: Changing

    private func edit(_ ids: some Sequence<UUID>, _ change: (inout MediaItem) -> Void) {
        for id in ids { if var item = byID[id] { change(&item); byID[id] = item } }
        rebuild()
        save()
    }

    func setFavorite(_ ids: Set<UUID>, _ on: Bool) { edit(ids) { $0.favorite = on } }
    func setCaption(_ id: UUID, _ text: String) { edit([id]) { $0.caption = text } }
    func setName(_ id: UUID, _ name: String) { edit([id]) { $0.name = name } }
    func setDate(_ id: UUID, _ date: Date) { edit([id]) { $0.created = date } }
    func setResume(_ id: UUID, _ time: Double?) { if let item = byID[id], item.resumeAt != time { edit([id]) { $0.resumeAt = time } } }
    func setText(_ found: [UUID: String]) { if !found.isEmpty { edit(found.keys) { $0.text = found[$0.id] } } }
    func moveToTrash(_ ids: Set<UUID>) { edit(ids) { $0.deletedAt = .now } }
    func restore(_ ids: Set<UUID>) { edit(ids) { $0.deletedAt = nil } }

    func deleteForever(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        for id in ids {
            byID[id] = nil
            thumbs.removeObject(forKey: id as NSUUID)
        }
        for i in albums.indices { albums[i].itemIDs.removeAll(where: ids.contains) }
        rebuild()
        save(removing: Array(ids))
    }

    private func purgeExpired() {
        let limit = Date.now.addingTimeInterval(-Double(Self.trashDays) * 86_400)
        deleteForever(Set(trash.filter { ($0.deletedAt ?? .now) < limit }.map(\.id)))
    }

    func daysLeft(_ item: MediaItem) -> Int {
        let gone = Date.now.timeIntervalSince(item.deletedAt ?? .now) / 86_400
        return max(0, Self.trashDays - Int(gone))
    }

    // MARK: Albums

    private func editAlbum(_ id: UUID, _ change: (inout Album) -> Void) {
        guard let i = albums.firstIndex(where: { $0.id == id }) else { return }
        change(&albums[i])
        revision += 1
        save()
    }

    @discardableResult
    func createAlbum(_ name: String, items: [UUID] = []) -> Album {
        let album = Album(id: UUID(), name: name, itemIDs: items)
        albums.append(album)
        save()
        return album
    }

    func add(_ ids: [UUID], to album: UUID) {
        editAlbum(album) { a in a.itemIDs += ids.filter { !a.itemIDs.contains($0) } }
    }

    func remove(_ ids: Set<UUID>, from album: UUID) { editAlbum(album) { $0.itemIDs.removeAll(where: ids.contains) } }
    func rename(_ album: UUID, to name: String) { editAlbum(album) { $0.name = name } }
    func setCover(_ id: UUID, of album: UUID) { editAlbum(album) { $0.coverID = id } }

    func deleteAlbum(_ id: UUID) {
        albums.removeAll { $0.id == id }
        save()
    }

    func moveAlbums(from: IndexSet, to: Int) {
        albums.move(fromOffsets: from, toOffset: to)
        save()
    }

    // MARK: Importing

    /// Encrypts one file and adds it. When this returns, the item is verified and the index is on disk.
    @discardableResult
    func add(_ source: ImportSource, to album: UUID?) async throws -> MediaItem {
        let blobs = blobs
        let item = try await Task.detached(priority: .userInitiated) { try await Ingest.run(source, into: blobs) }.value
        byID[item.id] = item
        if let i = albums.firstIndex(where: { $0.id == album }) { albums[i].itemIDs.append(item.id) }
        do {
            try await saveNow()
        } catch {
            byID[item.id] = nil
            for i in albums.indices { albums[i].itemIDs.removeAll { $0 == item.id } }
            blobs.delete(item.id)
            throw error
        }
        rebuild()
        return item
    }

    // MARK: Restoring

    /// Puts an item from a backup back under its old identity.
    func bringBack(_ item: MediaItem, from backup: BackupReader) async throws {
        let blobs = blobs
        try await Task.detached(priority: .userInitiated) { try backup.copy(item, into: blobs) }.value
        byID[item.id] = item
        do { try await saveNow() } catch {
            byID[item.id] = nil
            blobs.delete(item.id)
            throw error
        }
        rebuild()
    }

    func mergeAlbums(_ old: [Album]) {
        for var album in old {
            album.itemIDs.removeAll { byID[$0] == nil }
            if let i = albums.firstIndex(where: { $0.id == album.id }) {
                albums[i].itemIDs += album.itemIDs.filter { !albums[i].itemIDs.contains($0) }
            } else { albums.append(album) }
        }
        revision += 1
        save()
    }
}
