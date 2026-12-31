import UIKit
import UniformTypeIdentifiers

/// The Files screen. Shown through UIKit and kept alive here, because iOS closes the screen first
/// and only then hands over what was picked. A SwiftUI sheet is torn down by that point.
@MainActor
final class FilePicker: NSObject, UIDocumentPickerDelegate {
    enum Kind {
        case files, filesOnly, zip, folder
        var types: [UTType] {
            switch self {
            case .files: [.image, .movie, .zip]
            case .filesOnly: [.image, .movie]
            case .zip: [.zip]
            case .folder: [.folder]
            }
        }
    }

    enum Answer {
        case picked([URL])
        /// The screen closed and nothing came. If it still comes later, `picked` follows.
        case nothing
    }

    private static var current: FilePicker?
    private let picker: UIDocumentPickerViewController
    private let answer: (Answer) -> Void
    private var isDone = false

    static func show(_ kind: Kind, answer: @escaping (Answer) -> Void) {
        let new = FilePicker(kind, answer)
        current = new
        Task { await new.present() }
    }

    private init(_ kind: Kind, _ answer: @escaping (Answer) -> Void) {
        // Files come in as copies. Opening them in place needs a bookmark that iOS refuses to an app
        // re-signed under another app's ID, and then the choice silently never arrives. Folders can't be copied.
        picker = UIDocumentPickerViewController(forOpeningContentTypes: kind.types, asCopy: kind != .folder)
        self.answer = answer
        super.init()
        picker.allowsMultipleSelection = true
        picker.delegate = self
    }

    private func present() async {
        guard let root = UIApplication.shared.keyRoot else { return }
        // The menu or alert that led here may still be closing.
        for _ in 0..<20 where root.presentedViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(picker, animated: true)

        await waitUntilClosed()
        try? await Task.sleep(for: .seconds(4))
        if !isDone, Self.current === self { answer(.nothing) }
    }

    private func waitUntilClosed() async {
        while picker.presentingViewController != nil { try? await Task.sleep(for: .milliseconds(100)) }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        isDone = true
        Task {
            await waitUntilClosed() // so messages about the import can appear
            answer(urls.isEmpty ? .nothing : .picked(urls))
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { isDone = true }
}

/// Whether iOS will let this copy of the app open folders.
enum Signing {
    static let allowsFolders: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-foreign-signature") { return false }
        #endif
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url), let appID = appID(inProfile: data) else { return true }
        return matches(appID: appID, bundleID: Bundle.main.bundleIdentifier ?? "")
    }()

    /// The profile is a signed envelope around a plain property list.
    static func appID(inProfile data: Data) -> String? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return (plist["Entitlements"] as? [String: Any])?["application-identifier"] as? String
    }

    /// `appID` is "TEAMID.com.some.app", or ends in * when the profile covers many apps.
    static func matches(appID: String, bundleID: String) -> Bool {
        guard let dot = appID.firstIndex(of: ".") else { return true }
        return appID.hasSuffix("*") || appID[appID.index(after: dot)...] == bundleID
    }
}
