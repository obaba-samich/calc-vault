#if DEBUG
import AVFoundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Test-only content. Not compiled into the release app.
@MainActor
enum DemoData {
    private static var arguments: [String] { ProcessInfo.processInfo.arguments }

    static func prepareLaunch() {
        guard arguments.contains("-reset") else { return }
        try? FileManager.default.removeItem(at: Passcodes.root) // no folder = fresh install
        if let domain = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: domain) }
        Prefs.register()
        if arguments.contains("-skip-permissions") { UserDefaults.standard.set(true, forKey: Prefs.askedPermissions) }
    }

    static func fillIfAsked(_ store: VaultStore) async {
        guard arguments.contains("-demo"), store.vault.record.role == .main, store.library.isEmpty, store.trash.isEmpty else { return }
        do {
            for i in 0..<40 where i != 1 && i != 3 && i != 4 {
                let tall = i % 3 == 0
                let url = try photo(i, size: tall ? CGSize(width: 900, height: 1200) : CGSize(width: 1600, height: 1200))
                try await store.add(ImportSource(main: url, name: "Demo \(i)", created: date(i)), to: nil)
            }
            try await store.add(ImportSource(main: try await movie(seconds: 6, size: CGSize(width: 720, height: 1280)),
                                             name: "Demo 1", created: date(1)), to: nil)
            try await store.add(ImportSource(main: try photo(3, size: CGSize(width: 960, height: 1280)),
                                             live: try await movie(seconds: 2, size: CGSize(width: 720, height: 960)),
                                             name: "Demo 3", created: date(3)), to: nil)
            try await store.add(ImportSource(main: try gif(), name: "Demo 4", created: date(4)), to: nil)
            store.createAlbum("Trip", items: Array(store.library.prefix(9).map(\.id)))
            store.createAlbum("Pets", items: Array(store.library.suffix(7).map(\.id)))
            store.setFavorite(Set(store.library.prefix(5).map(\.id)), true)
        } catch { store.message = "Demo failed: \(error)" }
    }

    /// Fixed, so the month sections are the same whenever the tests run.
    private static func date(_ i: Int) -> Date { Date(timeIntervalSince1970: 1_780_000_000).addingTimeInterval(-Double(i) * 86_400 * 2.1 - 600) }

    static func photo(_ i: Int, size: CGSize) throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
            draw(i, size, context.cgContext)
        }
        return try ImportFetch.write(data, name: "IMG_\(1000 + i)", ext: "jpg")
    }

    private static func draw(_ i: Int, _ size: CGSize, _ context: CGContext) {
        let hue = CGFloat(i * 37 % 100) / 100
        let colors = [UIColor(hue: hue, saturation: 0.65, brightness: 0.95, alpha: 1).cgColor,
                      UIColor(hue: (hue + 0.15).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.45, alpha: 1).cgColor]
        let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        let text = "\(i)" as NSString
        text.draw(at: CGPoint(x: size.width * 0.35, y: size.height * 0.35),
                  withAttributes: [.font: UIFont.boldSystemFont(ofSize: size.height * 0.25), .foregroundColor: UIColor.white])
    }

    static func gif() throws -> URL {
        let url = try ImportFetch.write(Data(), name: "GIF_0001", ext: "gif")
        let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 8, nil)!
        CGImageDestinationSetProperties(target, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<8 {
            let size = CGSize(width: 300, height: 300)
            let frame = UIGraphicsImageRenderer(size: size).image { draw(i * 5, size, $0.cgContext) }
            CGImageDestinationAddImage(target, frame.cgImage!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.15]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(target) else { throw VaultError.unsupported }
        return url
    }

    static func movie(seconds: Int, size: CGSize) async throws -> URL {
        let url = try ImportFetch.write(Data(), name: "MOV_0001", ext: "mov")
        try FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? VaultError.saveFailed }
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * 20) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            guard let buffer else { throw VaultError.saveFailed }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width), height: Int(size.height),
                                    bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            draw(frame / 20 + 50, size, context)
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: size.height * 0.8, width: size.width * CGFloat(frame) / CGFloat(seconds * 20), height: 40))
            UIGraphicsPopContext()
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 20))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VaultError.saveFailed }
        return url
    }
}
#endif
