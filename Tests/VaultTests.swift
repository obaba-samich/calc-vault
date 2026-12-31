import AVFoundation
import CryptoKit
import XCTest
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
