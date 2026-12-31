import CryptoKit
import Foundation

enum VaultError: LocalizedError {
    case damaged, shortRead, unsupported, keychain(OSStatus), noKey, saveFailed, lockedZip

    var errorDescription: String? {
        switch self {
        case .damaged: return "This file is damaged and can't be opened."
        case .shortRead: return "The file changed while it was being read."
        case .unsupported: return "This kind of file isn't supported."
        case .keychain(let status): return "The keychain refused the request (\(status))."
        case .noKey: return "The key for this library is missing."
        case .lockedZip: return "The zip has a password. Unzip it in the Files app first."
        case .saveFailed: return "Couldn't save. The phone may be out of space."
        }
    }
}

/// Encrypted file made of independently sealed 1 MB blocks, so a video can be played and
/// scrubbed without ever writing a decrypted copy to disk.
///
/// Layout: 32-byte header (magic, block size, plain length, file id), then for each block
/// nonce (12) + ciphertext + tag (16). The header and block number are authenticated, so blocks
/// can't be swapped, cut off or moved between files.
enum SealedFile {
    static let magic = Data("CV01".utf8)
    static let headerSize = 32
    static let overhead = 28
    static let blockSize = 1 << 20

    fileprivate static func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    fileprivate static func tag(_ header: Data, _ index: UInt64) -> Data { header + bytes(index) }

    static func makeHeader(length: UInt64) -> Data {
        var random = Data(count: 16)
        random.withUnsafeMutableBytes { _ = SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        return magic + bytes(UInt32(blockSize)) + bytes(length) + random
    }

    /// Encrypts `source` into `destination`, then reads the result back and compares hashes.
    /// Only returns if the encrypted copy is known to be good.
    static func seal(_ source: URL, to destination: URL, key: SymmetricKey) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let length = try input.seekToEnd()
        try input.seek(toOffset: 0)
        try write(length: length, to: destination, key: key) { count in
            try input.read(upToCount: count) ?? Data()
        }
    }

    static func seal(_ data: Data, to destination: URL, key: SymmetricKey) throws {
        var offset = data.startIndex
        try write(length: UInt64(data.count), to: destination, key: key) { count in
            let end = min(offset + count, data.endIndex)
            defer { offset = end }
            return Data(data[offset..<end])
        }
    }

    private static func write(length: UInt64, to destination: URL, key: SymmetricKey,
                              next: (Int) throws -> Data) throws {
        let temporary = destination.appendingPathExtension("tmp")
        let files = FileManager.default
        try? files.removeItem(at: temporary)
        guard files.createFile(atPath: temporary.path, contents: nil) else { throw VaultError.saveFailed }
        do {
            let output = try FileHandle(forWritingTo: temporary)
            defer { try? output.close() }
            let header = makeHeader(length: length)
            try output.write(contentsOf: header)
            var hash = SHA256()
            var remaining = length
            var index: UInt64 = 0
            while remaining > 0 {
                try autoreleasepool {
                    let want = Int(min(UInt64(blockSize), remaining))
                    let block = try next(want)
                    guard block.count == want else { throw VaultError.shortRead }
                    hash.update(data: block)
                    let box = try AES.GCM.seal(block, using: key, authenticating: tag(header, index))
                    guard let combined = box.combined else { throw VaultError.damaged }
                    try output.write(contentsOf: combined)
                    remaining -= UInt64(want)
                    index += 1
                }
            }
            try output.synchronize()
            guard try SealedReader(url: temporary, key: key).sha256() == hash.finalize() else { throw VaultError.damaged }
            try? files.removeItem(at: destination)
            try files.moveItem(at: temporary, to: destination)
        } catch {
            try? files.removeItem(at: temporary)
            throw error
        }
    }
}

/// Random access reader for a `SealedFile`. Safe to use from several threads.
final class SealedReader: @unchecked Sendable {
    let length: Int
    private let handle: FileHandle
    private let key: SymmetricKey
    private let header: Data
    private let block: Int
    private let lock = NSLock()
    private var cached: (index: Int, data: Data)?

    init(url: URL, key: SymmetricKey) throws {
        handle = try FileHandle(forReadingFrom: url)
        self.key = key
        guard let head = try handle.read(upToCount: SealedFile.headerSize), head.count == SealedFile.headerSize,
              head.prefix(4) == SealedFile.magic else { throw VaultError.damaged }
        header = Data(head)
        let size = header[4..<8].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let plain = header[8..<16].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard size > 0, size <= 1 << 24, plain < 1 << 45 else { throw VaultError.damaged }
        block = Int(size)
        length = Int(plain)
        let blocks = (length + block - 1) / block
        let end = try handle.seekToEnd()
        guard end == UInt64(SealedFile.headerSize + length + blocks * SealedFile.overhead) else { throw VaultError.damaged }
    }

    deinit { try? handle.close() }

    func read(offset: Int, count: Int) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        var out = Data()
        var position = max(0, offset)
        let end = min(length, offset + count)
        while position < end {
            let index = position / block
            let data = try open(index)
            let from = position - index * block
            let to = min(data.count, from + end - position)
            out.append(data[from..<to])
            position += to - from
        }
        return out
    }

    func all() throws -> Data { try read(offset: 0, count: length) }

    func write(to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw VaultError.saveFailed }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }
        try eachBlock { try output.write(contentsOf: $0) }
    }

    func sha256() throws -> SHA256.Digest {
        var hash = SHA256()
        try eachBlock { hash.update(data: $0) }
        return hash.finalize()
    }

    private func eachBlock(_ body: (Data) throws -> Void) throws {
        var offset = 0
        while offset < length {
            try autoreleasepool { try body(try read(offset: offset, count: block)) }
            offset += block
        }
    }

    private func open(_ index: Int) throws -> Data {
        if let cached, cached.index == index { return cached.data }
        let plainSize = min(block, length - index * block)
        try handle.seek(toOffset: UInt64(SealedFile.headerSize + index * (block + SealedFile.overhead)))
        guard let raw = try handle.read(upToCount: plainSize + SealedFile.overhead),
              raw.count == plainSize + SealedFile.overhead else { throw VaultError.damaged }
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: raw), using: key,
                                    authenticating: SealedFile.tag(header, UInt64(index)))
        cached = (index, data)
        return data
    }
}
