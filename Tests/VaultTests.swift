import AVFoundation
import CryptoKit
import XCTest
import zlib
@testable import Calculator

@MainActor
final class VaultTests: XCTestCase {
    private var folder: URL!
    private let key = SymmetricKey(size: .bits256)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func noise(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: ($0 &* 2654435761) >> 7) }) }

    func testSealedFileRoundTrip() throws {
        let block = SealedFile.blockSize
        for size in [0, 1, block - 1, block, block + 1, block * 2 + 12345] {
            let plain = noise(size), source = folder.appendingPathComponent("plain"), sealed = folder.appendingPathComponent("sealed")
            try plain.write(to: source)
            try SealedFile.seal(source, to: sealed, key: key)
            let reader = try SealedReader(url: sealed, key: key)
            XCTAssertEqual(reader.length, size)
            XCTAssertEqual(try reader.all(), plain)
            for (offset, count) in [(0, 10), (block - 5, 10), (size / 2, block), (size - 3, 50), (size + 5, 5)] where offset >= 0 {
                let want = offset < size ? plain[offset..<min(size, offset + count)] : Data()
                XCTAssertEqual(try reader.read(offset: offset, count: count), Data(want), "\(size) @\(offset)")
            }
            if size > 1000 { XCTAssertNil(try Data(contentsOf: sealed).range(of: plain.prefix(64))) }
        }
    }

    func testTamperingIsCaught() throws {
        let sealed = folder.appendingPathComponent("sealed"), block = SealedFile.blockSize
        try SealedFile.seal(noise(block * 2), to: sealed, key: key)
        let good = try Data(contentsOf: sealed)

        XCTAssertThrowsError(try SealedReader(url: sealed, key: SymmetricKey(size: .bits256)).all())
        try good.dropLast(block + SealedFile.overhead).write(to: sealed)
        XCTAssertThrowsError(try SealedReader(url: sealed, key: key), "cut off")
        var swapped = Data(good.prefix(SealedFile.headerSize))
        let first = good[SealedFile.headerSize..<SealedFile.headerSize + block + SealedFile.overhead]
        swapped += good.suffix(block + SealedFile.overhead) + first
        try swapped.write(to: sealed)
        XCTAssertThrowsError(try SealedReader(url: sealed, key: key).all(), "blocks swapped")
        var flipped = good
        flipped[good.count / 2] ^= 1
        try flipped.write(to: sealed)
        XCTAssertThrowsError(try SealedReader(url: sealed, key: key).all(), "bit flipped")
    }

    func testFoldersBecomeAlbums() async throws {
        let record = VaultRecord(id: UUID(), role: .main, salt: Data(), rounds: 1, wrappedKey: Data(), codeLength: 4)
        defer { try? FileManager.default.removeItem(at: Passcodes.folder(record.id)) }
        let store = try await VaultStore.open(UnlockedVault(record: record, key: key))
        store.createAlbum("Trip")

        let files = FileManager.default
        let photo = try Data(contentsOf: DemoData.photo(1, size: CGSize(width: 400, height: 300)))
        let movie = try Data(contentsOf: await DemoData.movie(seconds: 1, size: CGSize(width: 320, height: 240)))
        let text = Data("hi".utf8)
        let contents: [(String, Data)] = [
            ("Trip/b10.jpg", photo), ("Trip/b2.JPG", photo), ("Trip/clip.mov", movie), ("Trip/notes.txt", text), ("Trip/song.mp3", text),
            ("Trip/.DS_Store", text), ("Trip/.hidden/x.jpg", photo), ("Trip/Beach/one.jpg", photo),
            ("Trip/Beach/.late.jpg.icloud", text), ("Trip/Broken/bad.jpg", text), ("Trip/Papers/a.pdf", text),
        ]
        for (path, data) in contents {
            let url = folder.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        await store.importFolders([folder.appendingPathComponent("Trip")])
        XCTAssertFalse(store.importer.isRunning)
        XCTAssertEqual(store.albums.map(\.name), ["Trip", "Trip (2)", "Beach"])
        XCTAssertEqual(store.albums.map { store.items(in: $0).map(\.name) }, [[], ["b2", "b10", "clip"], ["one"]])
        let result = try XCTUnwrap(store.summary)
        XCTAssertEqual(result.added, 4)
        XCTAssertEqual(result.failed, 2, "the broken photo, and the one that can't be downloaded")
        XCTAssertEqual(result.folders?.albums, 2)
        XCTAssertEqual(result.folders?.skipped, 3)
        XCTAssertTrue(files.fileExists(atPath: folder.appendingPathComponent("Trip/b2.JPG").path), "originals are left alone")

        // A folder with nothing to import says so instead of doing nothing.
        store.summary = nil
        await store.importFolders([folder.appendingPathComponent("Trip/Papers")])
        XCTAssertEqual(store.summary?.added, 0)
        XCTAssertEqual(store.albums.count, 3)
    }

    /// iOS makes this zip itself, the same way Compress in the Files app does.
    private func compress(_ folder: URL) throws -> URL {
        let target = self.folder.appendingPathComponent(folder.lastPathComponent + ".zip")
        var failure: NSError?
        var copy: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &failure) { made in
            copy = Result { try FileManager.default.copyItem(at: made, to: target) }
        }
        try XCTUnwrap(copy).get()
        return target
    }

    func testZippedFoldersBecomeAlbums() async throws {
        let record = VaultRecord(id: UUID(), role: .main, salt: Data(), rounds: 1, wrappedKey: Data(), codeLength: 4)
        defer { try? FileManager.default.removeItem(at: Passcodes.folder(record.id)) }
        let store = try await VaultStore.open(UnlockedVault(record: record, key: key))
        let photo = try Data(contentsOf: DemoData.photo(1, size: CGSize(width: 400, height: 300)))
        let movie = try Data(contentsOf: await DemoData.movie(seconds: 1, size: CGSize(width: 320, height: 240)))
        for (path, data) in [("Trip/b10.jpg", photo), ("Trip/b2.jpg", photo), ("Trip/Café/clip.mov", movie),
                             ("Trip/notes.txt", Data("hi".utf8)), ("Trip/.hidden.jpg", photo)] {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        let zip = try compress(folder.appendingPathComponent("Trip"))

        await store.importFiles([zip])
        XCTAssertEqual(store.albums.map(\.name), ["Trip", "Café"])
        XCTAssertEqual(store.albums.map { store.items(in: $0).map(\.name) }, [["b2", "b10"], ["clip"]])
        let video = try XCTUnwrap(store.library.first(where: \.isVideo))
        XCTAssertEqual(try store.blobs.data(video.id, .main), movie)
        XCTAssertEqual(store.summary?.added, 3)
        XCTAssertEqual(store.summary?.failed, 0)
        XCTAssertEqual(store.summary?.folders?.skipped, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path), "only the app's own copies may be deleted")

        // Into an open album instead.
        let album = store.createAlbum("Mine")
        await store.importFiles([zip], album: album.id)
        XCTAssertEqual(store.albums.map { store.items(in: $0).count }, [2, 1, 3])

        // Damage is noticed, and a file that isn't a zip gives a message.
        var bytes = try Data(contentsOf: zip)
        let archive = try ZipArchive(zip)
        let entry = try XCTUnwrap(archive.entries.first { $0.path.hasSuffix("clip.mov") })
        let start = try XCTUnwrap(bytes.range(of: Data("clip.mov".utf8))).upperBound
        for i in (start + 400)..<(start + 440) { bytes[i] ^= 0xff }
        let bad = folder.appendingPathComponent("bad.zip")
        try bytes.write(to: bad)
        XCTAssertThrowsError(try ZipArchive(bad).extract(entry, to: folder.appendingPathComponent("out")))
        try Data("not a zip, just some text".utf8).write(to: bad)
        store.summary = nil
        await store.importFiles([bad])
        XCTAssertEqual(store.summary?.failed, 1)
    }

    func testBigZips() throws {
        let fixture = "UEsDBBQAAAAIAAU5pljF7jFEEQAAAPAAAAAMAAAAQmlnL25vdGUudHh0y0jNyclXqMosMDNRyBgBbABQSwECFAMUAAAACAAFOaZYxe4xRP//////////DAAcAAAAAAAAAAAAgAH/////QmlnL25vdGUudHh0AQAYAPAAAAAAAAAAEQAAAAAAAAAAAAAAAAAAAFBLBgYsAAAAAAAAAC0ALQAAAAAAAAAAAAEAAAAAAAAAAQAAAAAAAABWAAAAAAAAADsAAAAAAAAAUEsGBwAAAACRAAAAAAAAAAEAAABQSwUGAAAAAP///////////////wAA"
        let url = folder.appendingPathComponent("big.zip"), out = folder.appendingPathComponent("out")
        try XCTUnwrap(Data(base64Encoded: fixture)).write(to: url)
        let archive = try ZipArchive(url)
        XCTAssertEqual(archive.entries.map(\.path), ["Big/note.txt"])
        try archive.extract(archive.entries[0], to: out)
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), String(repeating: "hello zip64 ", count: 20))

        // Over 4 GB without zip64, as Apple's Compress writes it. The gap takes no real space.
        func bytes(_ values: [(Int, Int)]) -> Data {
            Data(values.flatMap { value, size in (0..<size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } })
        }
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 0)
        var list = Data()
        for (name, text, offset) in [("a", "first", 0), ("b", "second", 1 << 32 + 100)] {
            let body = Data(text.utf8)
            let sum = Int(body.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(body.count)) })
            let shared = [(20, 2), (0, 2), (0, 2), (0, 2), (0, 2), (sum, 4), (body.count, 4), (body.count, 4), (1, 2), (0, 2)]
            try file.seek(toOffset: UInt64(offset))
            try file.write(contentsOf: bytes([(0x04034b50, 4)] + shared) + Data(name.utf8) + body)
            list += bytes([(0x02014b50, 4), (20, 2)] + shared + [(0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)]) + Data(name.utf8)
        }
        let listStart = Int(try file.offset())
        try file.write(contentsOf: list + bytes([(0x06054b50, 4), (0, 4), (2, 2), (2, 2), (list.count, 4), (listStart, 4), (0, 2)]))
        try file.close()
        let big = try ZipArchive(url)
        for (entry, want) in zip(big.entries, ["first", "second"]) {
            try big.extract(entry, to: out)
            XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), want)
        }
    }

    func testSigningCheck() {
        let profile = Data("junk<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>application-identifier</key><string>TEAM1.com.some.app</string></dict></dict></plist>junk".utf8)
        XCTAssertEqual(Signing.appID(inProfile: profile), "TEAM1.com.some.app")
        XCTAssertFalse(Signing.matches(appID: "TEAM1.com.some.app", bundleID: "com.obaba.calculator"))
        XCTAssertTrue(Signing.matches(appID: "TEAM1.com.obaba.calculator", bundleID: "com.obaba.calculator"))
        XCTAssertTrue(Signing.matches(appID: "TEAM1.*", bundleID: "com.obaba.calculator"))
    }

    func testImportPlayAndReopen() async throws {
        let record = VaultRecord(id: UUID(), role: .main, salt: Data(), rounds: 1, wrappedKey: Data(), codeLength: 4)
        let vault = UnlockedVault(record: record, key: key)
        defer { try? FileManager.default.removeItem(at: Passcodes.folder(record.id)) }
        let store = try await VaultStore.open(vault)

        let photo = try await store.add(ImportSource(main: try DemoData.photo(1, size: CGSize(width: 800, height: 600))), to: nil)
        XCTAssertEqual([photo.width, photo.height], [800, 600])
        let gif = try await store.add(ImportSource(main: try DemoData.gif()), to: nil)
        XCTAssertEqual(gif.kind, .gif)
        let source = try await DemoData.movie(seconds: 2, size: CGSize(width: 320, height: 240))
        let original = try Data(contentsOf: source)
        let video = try await store.add(ImportSource(main: source), to: nil)
        XCTAssertEqual(video.kind, .video)
        XCTAssertEqual(video.duration, 2, accuracy: 0.1)
        XCTAssertEqual(try store.blobs.data(video.id, .main), original)
        let thumb = await store.thumb(video.id)
        XCTAssertNotNil(thumb)

        // Plays through the decrypting loader.
        let asset = try SealedAssetLoader.asset(blobs: store.blobs, id: video.id, part: .main, ext: "mov")
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let frame = try await AVAssetImageGenerator(asset: asset).image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
        XCTAssertEqual(frame.width, 320)

        // Unsupported files are refused and leave nothing behind.
        let before = try FileManager.default.contentsOfDirectory(atPath: store.blobs.folder.path).count
        let text = try ImportFetch.write(Data("hi".utf8), name: "note", ext: "txt")
        do { try await store.add(ImportSource(main: text), to: nil); XCTFail("accepted a text file") } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.blobs.folder.path).count, before)

        let album = store.createAlbum("A", items: [photo.id, video.id])
        store.moveToTrash([photo.id])
        store.deleteForever([gif.id])

        let again = try await VaultStore.open(vault)
        XCTAssertEqual(again.library.map(\.id), [video.id])
        XCTAssertEqual(again.trash.map(\.id), [photo.id])
        XCTAssertEqual(again.albums.first?.id, album.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.blobs.url(gif.id, .main).path))

        // A damaged index falls back to the previous one, and is never replaced by an empty one.
        try Data("junk".utf8).write(to: again.blobs.folder.appendingPathComponent("index"))
        let recovered = try await VaultStore.open(vault)
        XCTAssertTrue(recovered.item(video.id) != nil)
        try Data("junk".utf8).write(to: again.blobs.folder.appendingPathComponent("index"))
        try Data("junk".utf8).write(to: again.blobs.folder.appendingPathComponent("index.old"))
        do { _ = try await VaultStore.open(vault); XCTFail("opened a damaged library as empty") } catch {}
    }
}
