import SwiftUI
import UniformTypeIdentifiers

/// The Files screen.
struct FilePicker: UIViewControllerRepresentable {
    enum Kind: Identifiable {
        case files, filesOnly, zip, folder
        var id: Self { self }
        var types: [UTType] {
            switch self {
            case .files: [.image, .movie, .zip]
            case .filesOnly: [.image, .movie]
            case .zip: [.zip]
            case .folder: [.folder]
            }
        }
    }

    let kind: Kind
    /// nil when cancelled.
    let done: ([URL]?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Files come in as copies. Opening them in place needs a bookmark that iOS refuses to an app
        // re-signed under another app's ID, and then the choice silently never arrives. Folders can't be copied.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: kind.types, asCopy: kind != .folder)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: ([URL]?) -> Void
        init(done: @escaping ([URL]?) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done(nil) }
    }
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
