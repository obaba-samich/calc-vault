import UIKit
import UniformTypeIdentifiers

/// The Files screen. Kept alive here, because iOS closes the screen first and only then hands over what
/// was picked; a SwiftUI sheet is torn down by that point. It has its own window, so a closing menu,
/// message or SwiftUI update in the gallery can't take it down.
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
    private let isOpen: () -> Bool
    private let answer: (Answer) -> Void
    private var isDone = false
    private var window: UIWindow?

    /// `isOpen` says whether the gallery is still open. Nothing may appear over the calculator.
    static func show(_ kind: Kind, isOpen: @escaping () -> Bool, answer: @escaping (Answer) -> Void) {
        close()
        let new = FilePicker(kind, isOpen, answer)
        current = new
        Task { await new.present() }
    }

    /// Takes the Files screen away at once, for locking.
    static func close() {
        current?.removeWindow()
        current = nil
    }

    private func removeWindow() {
        guard let window else { return }
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        self.window = nil
        UIApplication.shared.keyRoot?.viewIfLoaded?.window?.makeKey()
    }

    private init(_ kind: Kind, _ isOpen: @escaping () -> Bool, _ answer: @escaping (Answer) -> Void) {
        self.isOpen = isOpen
        // Files come in as copies. Opening them in place needs a bookmark that iOS refuses to an app
        // re-signed under another app's ID, and then the choice silently never arrives. Folders can't be copied.
        picker = UIDocumentPickerViewController(forOpeningContentTypes: kind.types, asCopy: kind != .folder)
        self.answer = answer
        super.init()
        picker.allowsMultipleSelection = true
        picker.delegate = self
    }

    private func present() async {
        guard isOpen(), let scene = UIApplication.shared.mainScene else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal + 1 // under the privacy shield
        window.overrideUserInterfaceStyle = .dark
        window.tintColor = .systemOrange
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        self.window = window
        window.rootViewController?.present(picker, animated: true)
        for _ in 0..<40 where picker.presentingViewController == nil { try? await Task.sleep(for: .milliseconds(50)) }

        await waitUntilClosed()
        try? await Task.sleep(for: .seconds(4))
        guard !isDone else { return }
        removeWindow()
        if isOpen(), Self.current === self { answer(.nothing) }
    }

    private func waitUntilClosed() async {
        while picker.presentingViewController != nil { try? await Task.sleep(for: .milliseconds(100)) }
        // The window stays until the answer is in, but must not block the gallery.
        window?.isUserInteractionEnabled = false
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        isDone = true
        Task {
            await waitUntilClosed() // so messages about the import can appear
            removeWindow()
            answer(urls.isEmpty ? .nothing : .picked(urls))
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        isDone = true
        Task {
            await waitUntilClosed()
            removeWindow()
        }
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
