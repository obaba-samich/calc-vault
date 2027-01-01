import CryptoKit
import Foundation

/// Finds exact copies by comparing contents. Sizes are compared first, so very little has to be decrypted.
enum Copies {
    private static func size(_ url: URL?) -> Int64 {
        guard let url else { return 0 }
        return Int64((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0)
    }

    private static func sha256(_ url: URL) throws -> SHA256.Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try file.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return hash.finalize()
    }

    /// The item that already holds exactly this file, if any.
    static func match(_ source: ImportSource, in items: [MediaItem], blobs: BlobStore) -> UUID? {
        let bytes = size(source.main) + size(source.live)
        let close = items.filter { $0.bytes == bytes && ($0.kind == .live) == (source.live != nil) }
        guard bytes > 0, !close.isEmpty, let main = try? sha256(source.main) else { return nil }
        let live = source.live.flatMap { try? sha256($0) }
        return close.first { item in
            guard (try? blobs.reader(item.id, .main).sha256()) == main else { return false }
            return source.live == nil || live != nil && (try? blobs.reader(item.id, .live).sha256()) == live
        }?.id
    }

    /// Sets of items with the same contents. Each set starts with the one that was added first.
    static func groups(_ items: [MediaItem], blobs: BlobStore) -> [[MediaItem]] {
        var out: [[MediaItem]] = []
        for same in Dictionary(grouping: items, by: { "\($0.bytes) \($0.kind.rawValue)" }).values where same.count > 1 {
            var byHash: [String: [MediaItem]] = [:]
            for item in same {
                guard let main = try? blobs.reader(item.id, .main).sha256() else { continue }
                var id = main.description
                if item.kind == .live {
                    guard let live = try? blobs.reader(item.id, .live).sha256() else { continue }
                    id += live.description
                }
                byHash[id, default: []].append(item)
            }
            out += byHash.values.filter { $0.count > 1 }.map { $0.sorted { $0.added < $1.added } }
        }
        return out.sorted { $0[0].created > $1[0].created }
    }
}

extension VaultStore {
    /// Keeps the first of each set and moves the rest to Recently Deleted. The one that stays takes over
    /// their albums, heart and caption.
    func keepOne(of groups: [[MediaItem]]) {
        var extra: Set<UUID> = []
        for group in groups {
            guard let keeper = group.first else { continue }
            let rest = group.dropFirst(), ids = Set(rest.map(\.id))
            for album in albums where !ids.isDisjoint(with: album.itemIDs) { add([keeper.id], to: album.id) }
            if !keeper.favorite, rest.contains(where: \.favorite) { setFavorite([keeper.id], true) }
            if keeper.caption.isEmpty, let caption = rest.first(where: { !$0.caption.isEmpty })?.caption { setCaption(keeper.id, caption) }
            extra.formUnion(ids)
        }
        moveToTrash(extra)
    }
}
