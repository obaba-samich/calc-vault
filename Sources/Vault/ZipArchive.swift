import Foundation
import zlib

/// Just enough of the zip format to import from it: stored and deflated files, zip64, and the
/// slightly wrong zips over 4 GB that Apple's own Compress makes. Never writes to a path from the zip.
struct ZipArchive: Sendable {
    struct Entry: Sendable {
        var path: String
        var modified: Date?
        fileprivate var isLocked: Bool
        fileprivate var method: Int
        fileprivate var crc: UInt32
        fileprivate var packed: UInt64
        fileprivate var offset: UInt64
    }

    let url: URL
    private(set) var entries: [Entry] = []

    init(_ url: URL) throws {
        self.url = url
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()

        // The end record is last, before an optional comment of up to 64 KB.
        let tailStart = length - min(length, 22 + 65_535)
        let tail = try Self.read(file, at: tailStart, count: Int(length - tailStart))
        guard tail.count >= 22, let at = stride(from: tail.count - 22, through: 0, by: -1).first(where: {
            tail.u32($0) == 0x0605_4b50 && $0 + 22 + tail.u16($0 + 20) <= tail.count
        }) else { throw VaultError.damaged }
        var listEnd = tailStart + UInt64(at)
        var listSize = UInt64(tail.u32(at + 12))
        if listEnd >= 20 {
            let locator = try Self.read(file, at: listEnd - 20, count: 20)
            if locator.u32(0) == 0x0706_4b50, locator.u64(8) <= length {
                let record = try Self.read(file, at: locator.u64(8), count: 56)
                guard record.u32(0) == 0x0606_4b50 else { throw VaultError.damaged }
                listEnd = locator.u64(8)
                listSize = record.u64(40)
            }
        }
        guard listSize <= listEnd, listSize < 1 << 29 else { throw VaultError.damaged }
        let list = try Self.read(file, at: listEnd - listSize, count: Int(listSize))

        // Read to the end of the list and ignore the stored count, which wraps at 65,536 in Apple's zips.
        var i = 0
        while i + 46 <= list.count {
            guard list.u32(i) == 0x0201_4b50 else { throw VaultError.damaged }
            let flags = list.u16(i + 8), nameEnd = i + 46 + list.u16(i + 28), extraEnd = nameEnd + list.u16(i + 30)
            let next = extraEnd + list.u16(i + 32)
            guard next <= list.count else { throw VaultError.damaged }
            var packed = UInt64(list.u32(i + 20)), offset = UInt64(list.u32(i + 42)), hasBigOffset = false
            var e = nameEnd
            while e + 4 <= extraEnd {
                let end = min(e + 4 + list.u16(e + 2), extraEnd)
                if list.u16(e) == 1 {
                    // Only the fields that didn't fit are here, in this order.
                    var field = e + 4
                    func take(_ needed: Bool) -> UInt64? {
                        guard needed, field + 8 <= end else { return nil }
                        defer { field += 8 }
                        return list.u64(field)
                    }
                    _ = take(list.u32(i + 24) == .max)
                    if let big = take(packed == 0xffff_ffff) { packed = big }
                    if let big = take(offset == 0xffff_ffff) { offset = big; hasBigOffset = true }
                }
                e = end
            }
            let name = list[(i + 46)..<nameEnd]
            // Apple's zips over 4 GB drop the high part of each position, so look for where the file really starts.
            if length > 1 << 32, !hasBigOffset {
                while offset + 30 + UInt64(name.count) <= listEnd, !(try Self.starts(name, in: file, at: offset)) { offset += 1 << 32 }
            }
            entries.append(Entry(
                path: (String(bytes: name, encoding: .utf8) ?? String(bytes: name, encoding: .isoLatin1) ?? "?").precomposedStringWithCanonicalMapping,
                modified: Self.date(day: list.u16(i + 14), time: list.u16(i + 12)), isLocked: flags & 1 == 1,
                method: list.u16(i + 10), crc: list.u32(i + 16), packed: packed, offset: offset))
            i = next
        }
    }

    private static func starts(_ name: ArraySlice<UInt8>, in file: FileHandle, at offset: UInt64) throws -> Bool {
        let header = try read(file, at: offset, count: 30 + name.count)
        return header.u32(0) == 0x0403_4b50 && header.u16(26) == name.count && header[30...].elementsEqual(name)
    }

    /// Unpacks one file and checks it against its checksum.
    func extract(_ entry: Entry, to target: URL) throws {
        guard !entry.isLocked else { throw VaultError.lockedZip }
        guard entry.method == 0 || entry.method == 8 else { throw VaultError.unsupported }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let header = try Self.read(file, at: entry.offset, count: 30)
        guard header.u32(0) == 0x0403_4b50 else { throw VaultError.damaged }
        try file.seek(toOffset: entry.offset + 30 + UInt64(header.u16(26)) + UInt64(header.u16(28)))

        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw VaultError.saveFailed }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var sum: uLong = crc32(0, nil, 0)
        func write(_ bytes: UnsafeBufferPointer<UInt8>) throws {
            guard bytes.count > 0 else { return }
            sum = crc32(sum, bytes.baseAddress, uInt(bytes.count))
            try output.write(contentsOf: Data(bytes))
        }

        if entry.method == 0 {
            var left = entry.packed
            while left > 0 {
                try autoreleasepool {
                    guard let data = try file.read(upToCount: Int(min(left, 1 << 20))), !data.isEmpty else { throw VaultError.damaged }
                    left -= UInt64(data.count)
                    try [UInt8](data).withUnsafeBufferPointer(write)
                }
            }
        } else {
            try Self.inflateAll(from: file, write)
        }
        guard UInt32(truncatingIfNeeded: sum) == entry.crc else { throw VaultError.damaged }
        if let modified = entry.modified {
            try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
        }
    }

    private static func inflateAll(from file: FileHandle, _ write: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        // zlib remembers where the stream lives, so it needs an address that never moves.
        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        stream.initialize(to: z_stream())
        defer { stream.deallocate() }
        guard inflateInit2_(stream, -15, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw VaultError.saveFailed }
        defer { inflateEnd(stream) }
        var output = [UInt8](repeating: 0, count: 1 << 18)
        var status = Z_OK
        while status != Z_STREAM_END {
            try autoreleasepool {
                guard let data = try file.read(upToCount: 1 << 18), !data.isEmpty else { throw VaultError.damaged }
                var input = [UInt8](data)
                try input.withUnsafeMutableBufferPointer { source in
                    stream.pointee.next_in = source.baseAddress
                    stream.pointee.avail_in = uInt(source.count)
                    repeat {
                        try output.withUnsafeMutableBufferPointer { room in
                            stream.pointee.next_out = room.baseAddress
                            stream.pointee.avail_out = uInt(room.count)
                            status = inflate(stream, Z_NO_FLUSH)
                            guard [Z_OK, Z_STREAM_END, Z_BUF_ERROR].contains(status) else { throw VaultError.damaged }
                            try write(UnsafeBufferPointer(rebasing: room[..<(room.count - Int(stream.pointee.avail_out))]))
                        }
                    } while status != Z_STREAM_END && stream.pointee.avail_out == 0
                }
            }
        }
    }

    private static func read(_ file: FileHandle, at offset: UInt64, count: Int) throws -> [UInt8] {
        try file.seek(toOffset: offset)
        guard count > 0 else { return [] }
        guard let data = try file.read(upToCount: count), data.count == count else { throw VaultError.damaged }
        return [UInt8](data)
    }

    private static func date(day: Int, time: Int) -> Date? {
        guard day != 0 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 1980 + (day >> 9), month: day >> 5 & 15, day: day & 31, hour: time >> 11, minute: time >> 5 & 63, second: (time & 31) * 2))
    }
}

private extension [UInt8] {
    func u16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
}

/// The photos and videos in a zip, with the folder each one sits in.
struct ZipScan: Sendable {
    let archive: ZipArchive
    var files: [(entry: ZipArchive.Entry, folder: FolderScan.Folder)] = []
    var skipped = 0

    init(_ url: URL) throws {
        archive = try ZipArchive(url)
        for entry in archive.entries where !entry.path.hasSuffix("/") {
            let parts = entry.path.split(separator: "/").map(String.init)
            guard let name = parts.last, !parts.contains(where: { $0.hasPrefix(".") || $0 == "__MACOSX" }) else { continue }
            guard FolderScan.isMedia((name as NSString).pathExtension) else { skipped += 1; continue }
            let inside = parts.dropLast()
            files.append((entry, .init(url: url.appendingPathComponent(inside.joined(separator: "/"), isDirectory: true),
                                       name: inside.last ?? url.deletingPathExtension().lastPathComponent)))
        }
        files.sort {
            let (a, b) = ($0.folder.url.path, $1.folder.url.path)
            return (a == b ? $0.entry.path.localizedStandardCompare($1.entry.path) : a.localizedStandardCompare(b)) == .orderedAscending
        }
    }
}
