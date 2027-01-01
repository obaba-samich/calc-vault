import AVFoundation
import CoreImage
import CryptoKit
import UIKit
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
        func photo(_ i: Int) throws -> Data { try Data(contentsOf: DemoData.photo(i, size: CGSize(width: 400, height: 300))) }
        let movie = try Data(contentsOf: await DemoData.movie(seconds: 1, size: CGSize(width: 320, height: 240)))
        let text = Data("hi".utf8)
        let contents: [(String, Data)] = [
            ("Trip/b10.jpg", try photo(1)), ("Trip/b2.JPG", try photo(2)), ("Trip/clip.mov", movie), ("Trip/notes.txt", text), ("Trip/song.mp3", text),
            ("Trip/.DS_Store", text), ("Trip/.hidden/x.jpg", try photo(3)), ("Trip/Beach/one.jpg", try photo(4)),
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
        func photo(_ i: Int) throws -> Data { try Data(contentsOf: DemoData.photo(i, size: CGSize(width: 400, height: 300))) }
        let movie = try Data(contentsOf: await DemoData.movie(seconds: 1, size: CGSize(width: 320, height: 240)))
        for (path, data) in [("Trip/b10.jpg", try photo(1)), ("Trip/b2.jpg", try photo(2)), ("Trip/Café/clip.mov", movie),
                             ("Trip/notes.txt", Data("hi".utf8)), ("Trip/.hidden.jpg", try photo(3))] {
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

    func testHoldingAKeyForFaceID() {
        let defaults = UserDefaults.standard
        defer { for key in [Prefs.holdKey, Prefs.holdOnZero] { defaults.removeObject(forKey: key) } }
        XCTAssertTrue(HoldKey.opens(.equals, display: "0"))
        XCTAssertTrue(HoldKey.opens(.equals, display: "1,234"))
        XCTAssertFalse(HoldKey.opens(.clear, display: "0"))
        defaults.set(true, forKey: Prefs.holdOnZero)
        XCTAssertTrue(HoldKey.opens(.equals, display: "0"))
        XCTAssertFalse(HoldKey.opens(.equals, display: "1,234"))
        XCTAssertFalse(HoldKey.opens(.equals, display: "0."))
        defaults.set(HoldKey.zero.rawValue, forKey: Prefs.holdKey)
        XCTAssertTrue(HoldKey.opens(.digit(0), display: "0"))
        XCTAssertFalse(HoldKey.opens(.digit(1), display: "0"))
        XCTAssertFalse(HoldKey.opens(.equals, display: "0"))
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

    private func emptyStore() async throws -> VaultStore {
        let record = VaultRecord(id: UUID(), role: .main, salt: Data(), rounds: 1, wrappedKey: Data(), codeLength: 4)
        addTeardownBlock { try? FileManager.default.removeItem(at: Passcodes.folder(record.id)) }
        return try await VaultStore.open(UnlockedVault(record: record, key: SymmetricKey(size: .bits256)))
    }

    private func put(_ data: Data, _ path: String) throws -> URL {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func picture(_ i: Int) throws -> Data { try Data(contentsOf: DemoData.photo(i, size: CGSize(width: 400, height: 300))) }

    func testLibrariesFromOlderVersionsStillOpen() throws {
        let old = """
        {"version":1,"albums":[],"items":[{"id":"\(UUID())","kind":"video","name":"a","ext":"mov","width":1,"height":2,"duration":3,
        "created":1,"added":2,"bytes":4,"favorite":true,"caption":"hi"}]}
        """
        let index = try JSONDecoder().decode(VaultIndex.self, from: Data(old.utf8))
        XCTAssertEqual(index.items.first?.caption, "hi")
        XCTAssertNil(index.items.first?.resumeAt)
        XCTAssertNil(index.items.first?.text)
    }

    func testDuplicatesAreSkippedAndFound() async throws {
        let store = try await emptyStore()
        let a = try put(picture(1), "a.jpg"), b = try put(picture(1), "b.jpg"), c = try put(picture(2), "c.jpg")
        let album = store.createAlbum("A")
        await store.importFiles([a, c])
        await store.importFiles([b], album: album.id)
        XCTAssertEqual(store.library.count, 2)
        XCTAssertEqual(store.summary?.copies, 1)
        XCTAssertEqual(store.items(in: store.albums[0]).map(\.name), ["a"], "the one that's there goes into the album")

        UserDefaults.standard.set(false, forKey: Prefs.skipsCopies)
        defer { UserDefaults.standard.removeObject(forKey: Prefs.skipsCopies) }
        await store.importFiles([b], album: album.id)
        XCTAssertEqual(store.library.count, 3)
        let extra = try XCTUnwrap(store.library.first { $0.name == "b" })
        store.setFavorite([extra.id], true)
        store.remove([try XCTUnwrap(store.library.first { $0.name == "a" }).id], from: album.id)
        let groups = Copies.groups(store.library, blobs: store.blobs)
        XCTAssertEqual(groups.map { $0.map(\.name) }, [["a", "b"]])
        store.keepOne(of: groups)
        XCTAssertEqual(Set(store.library.map(\.name)), ["a", "c"])
        XCTAssertEqual(store.trash.map(\.name), ["b"])
        XCTAssertEqual(store.items(in: store.albums[0]).map(\.name), ["a"])
        XCTAssertTrue(try XCTUnwrap(store.library.first { $0.name == "a" }).favorite)
    }

    func testFolderInFiles() async throws {
        let store = try await emptyStore(), files = FileManager.default
        for (path, data) in [("Drop/Trip/one.jpg", try picture(1)), ("Drop/Trip/Beach/two.jpg", try picture(2)), ("Drop/Import/loose.jpg", try picture(3)),
                             ("Drop/Papers/notes.txt", Data("hi".utf8)), ("Drop/Papers/broken.jpg", Data("hi".utf8)), ("Zipped/four.jpg", try picture(4))] {
            _ = try put(data, path)
        }
        let drop = folder.appendingPathComponent("Drop")
        try files.moveItem(at: compress(folder.appendingPathComponent("Zipped")), to: drop.appendingPathComponent("Zipped.zip"))
        XCTAssertEqual(DropFolder.waiting(drop), 5)
        await store.importDropped(from: drop)
        XCTAssertEqual(Set(store.library.map(\.name)), ["one", "two", "loose", "four"])
        XCTAssertEqual(store.albums.map(\.name).sorted(), ["Beach", "Trip", "Zipped"])
        // Only what came in safely is gone. The zip stays too, because not everything worked.
        XCTAssertEqual(Set(try files.subpathsOfDirectory(atPath: drop.path)), ["Import", "Papers", "Papers/notes.txt", "Papers/broken.jpg", "Zipped.zip"])
        try files.removeItem(at: drop.appendingPathComponent("Papers"))
        await store.importDropped(from: drop)
        XCTAssertEqual(try files.subpathsOfDirectory(atPath: drop.path), ["Import"])
        XCTAssertEqual(store.library.count, 4)
        XCTAssertEqual(store.albums.count, 3, "the same zip again makes no second album")
    }

    func testPastedFolder() async throws {
        let store = try await emptyStore()
        _ = try put(picture(1), "Trip/one.jpg")
        _ = try put(picture(2), "Trip/Beach/two.jpg")
        let provider = NSItemProvider()
        let trip = folder.appendingPathComponent("Trip")
        provider.registerFileRepresentation(forTypeIdentifier: "public.folder", fileOptions: [], visibility: .all) { done in
            done(trip, false, nil)
            return nil
        }
        await store.importPasted([provider])
        XCTAssertEqual(store.library.count, 2, store.summary?.reason ?? "")
        XCTAssertEqual(store.albums.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trip.appendingPathComponent("one.jpg").path))
    }

    func testBackupAndRestore() async throws {
        let store = try await emptyStore()
        let a = try put(picture(1), "a.jpg")
        let live = ImportSource(main: try put(picture(2), "live/l.jpg"), live: try await DemoData.movie(seconds: 1, size: CGSize(width: 320, height: 240)))
        let movie = try await DemoData.movie(seconds: 2, size: CGSize(width: 320, height: 240)), original = try Data(contentsOf: movie)
        await store.importFiles([a])
        let liveID = try await store.add(live, to: nil).id, video = try await store.add(ImportSource(main: movie), to: nil)
        let album = store.createAlbum("Trip", items: [video.id, liveID])
        store.setCaption(video.id, "hello")
        let made = await store.backUp(password: "correct horse")
        let url = try XCTUnwrap(made, store.message ?? "")

        XCTAssertThrowsError(try BackupReader(url, password: "wrong horse"))
        let other = try await emptyStore()
        await other.restore(try BackupReader(url, password: "correct horse"))
        XCTAssertEqual(other.summary?.added, 3)
        XCTAssertEqual(other.library.map(\.id), store.library.map(\.id))
        XCTAssertEqual(other.items(in: try XCTUnwrap(other.albums.first { $0.id == album.id })).map(\.id), [video.id, liveID])
        XCTAssertEqual(other.item(video.id)?.caption, "hello")
        XCTAssertEqual(try other.blobs.data(video.id, .main), original)
        XCTAssertEqual(try other.blobs.data(liveID, .live), try store.blobs.data(liveID, .live))
        let again = try await VaultStore.open(other.vault)
        XCTAssertEqual(again.library.count, 3)

        // A second time changes nothing.
        await other.restore(try BackupReader(url, password: "correct horse"))
        XCTAssertEqual(other.summary?.copies, 3)
        XCTAssertEqual(other.library.count, 3)

        // A backup that was cut off gives back what it can, and damage is never let through.
        let bytes = try Data(contentsOf: url)
        let cut = try put(bytes.dropLast(1000), "cut.backup")
        let partly = try await emptyStore()
        await partly.restore(try BackupReader(cut, password: "correct horse"))
        XCTAssertEqual([partly.summary?.added, partly.summary?.failed], [2, 1])
        var flipped = bytes
        flipped[bytes.count - 2000] ^= 1
        let bad = try put(flipped, "bad.backup")
        let damaged = try await emptyStore()
        await damaged.restore(try BackupReader(bad, password: "correct horse"))
        XCTAssertEqual(damaged.summary?.failed, 1)
        XCTAssertThrowsError(try BackupReader(a, password: "x"), "not a backup")
    }

    func testPhotoEdit() throws {
        let context = CIContext(), data = try picture(1)
        func size(_ edit: PhotoEdit) throws -> [CGFloat] {
            let image = try XCTUnwrap(try UIImage(data: edit.export(data, using: context)))
            return [image.size.width * image.scale, image.size.height * image.scale]
        }
        XCTAssertEqual(try size(PhotoEdit()), [400, 300])
        XCTAssertEqual(try size(PhotoEdit(turns: 1)), [300, 400])
        XCTAssertEqual(try size(PhotoEdit(crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))), [200, 300])
        XCTAssertEqual(try size(PhotoEdit(look: .noir, exposure: 0.3, contrast: 0.2, saturation: -0.2, warmth: 0.5, sharpness: 0.5)), [400, 300])

        // The top left of a picture that is red there and blue everywhere else.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let marked = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).jpegData(withCompressionQuality: 1) { c in
            UIColor.blue.setFill(); c.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
            UIColor.red.setFill(); c.fill(CGRect(x: 0, y: 0, width: 100, height: 50))
        }
        func isRed(_ edit: PhotoEdit) throws -> Bool {
            let image = try XCTUnwrap(try CIImage(data: edit.export(marked, using: context)))
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: image.extent.midX, y: image.extent.midY, width: 1, height: 1),
                           format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            return pixel[0] > 150 && pixel[2] < 100
        }
        let corner = CGRect(x: 0, y: 0, width: 0.5, height: 0.5), opposite = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        XCTAssertTrue(try isRed(PhotoEdit(crop: corner)))
        XCTAssertFalse(try isRed(PhotoEdit(crop: opposite)))
        XCTAssertTrue(try isRed(PhotoEdit(turns: 1, crop: opposite)), "turning right takes the top left to the top right")
        XCTAssertTrue(try isRed(PhotoEdit(mirrored: true, crop: opposite)))
    }

    func testTextInPhotos() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let card = UIGraphicsImageRenderer(size: CGSize(width: 1000, height: 400), format: format).pngData { c in
            UIColor.white.setFill(); c.fill(CGRect(x: 0, y: 0, width: 1000, height: 400))
            ("GIFT CARD" as NSString).draw(at: CGPoint(x: 80, y: 120), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 130)])
        }
        XCTAssertTrue(try TextReader.text(in: card).uppercased().contains("GIFT"))
    }
}
