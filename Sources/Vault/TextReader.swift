import ImageIO
import Vision

/// Finds the words in photos on the phone itself, so the library can be searched for them.
/// The result is saved in the encrypted index like everything else.
enum TextReader {
    static func text(in data: Data) throws -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 2400,
              ] as CFDictionary) else { throw VaultError.unsupported }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.3 }.map(\.string)
        return String(lines.joined(separator: "\n").prefix(4000))
    }
}

extension VaultStore {
    /// Goes through photos that haven't been read yet, one at a time, until cancelled.
    func readText() async {
        var failed: Set<UUID> = [], found: [UUID: String] = [:]
        defer { setText(found) }
        while !Task.isCancelled {
            // Importing and watching come first.
            guard !importer.isRunning, Prefs.bool(Prefs.readsText) else { try? await Task.sleep(for: .seconds(3)); continue }
            guard let item = library.first(where: { !$0.isVideo && $0.kind != .gif && $0.text == nil && found[$0.id] == nil && !failed.contains($0.id) })
            else {
                setText(found)
                found = [:]
                try? await Task.sleep(for: .seconds(5))
                continue
            }
            let blobs = blobs
            let text = await Task.detached(priority: .background) { try? TextReader.text(in: blobs.data(item.id, .main)) }.value
            if let text { found[item.id] = text } else { failed.insert(item.id) }
            if found.count >= 25 { setText(found); found = [:] }
            try? await Task.sleep(for: .milliseconds(80))
        }
    }
}
