import UIKit
import UniformTypeIdentifiers

/// The Files screen, for picking or for saving. It just waits: whatever is picked is handed on, and if
/// nothing comes, nothing happens.
///
/// It is kept alive here because iOS closes the screen first and only then hands over what was picked,
/// when a SwiftUI sheet is already torn down. It has its own window so that a closing menu, message or
/// SwiftUI update in the gallery can't take it down.
@MainActor
final class FilePicker: NSObject, UIDocumentPickerDelegate {
    enum Kind {
        case files, filesOnly, zip, folder, backup
        var types: [UTType] {
            switch self {
            case .files: [.image, .movie, .zip]
            case .filesOnly: [.image, .movie]
            case .zip: [.zip]
            case .folder: [.folder]
            case .backup: [.data]
            }
        }
    }

    /// Lets touches through to the gallery whenever no Files screen is up.
    private final class Window: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            rootViewController?.presentedViewController == nil ? nil : super.hitTest(point, with: event)
        }
    }

    private static var current: FilePicker?
    private let picker: UIDocumentPickerViewController
    private let picked: ([URL]) -> Void
    private var cancelled: (() -> Void)?
    private var window: UIWindow?

    static func show(_ kind: Kind, picked: @escaping ([URL]) -> Void) {
        // Files come in as copies. Opening them in place needs a bookmark that iOS refuses to an app
        // re-signed under another app's ID, and then the choice silently never arrives. Folders can't be copied.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: kind.types, asCopy: kind != .folder)
        picker.allowsMultipleSelection = kind != .backup
        open(picker, picked)
    }

    /// Puts a copy of `file` wherever the person chooses. Says whether they did.
    static func save(_ file: URL, done: @escaping (Bool) -> Void) {
        open(UIDocumentPickerViewController(forExporting: [file], asCopy: true)) { _ in done(true) }
        current?.cancelled = { done(false) }
    }

    private static func open(_ picker: UIDocumentPickerViewController, _ picked: @escaping ([URL]) -> Void) {
        close()
        guard let scene = UIApplication.shared.mainScene else { return }
        let new = FilePicker(picker, picked)
        let window = Window(windowScene: scene)
        window.windowLevel = .normal + 1 // under the privacy shield
        window.overrideUserInterfaceStyle = .dark
        window.tintColor = .systemOrange
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        new.window = window
        current = new
        window.rootViewController?.present(picker, animated: true)
    }

    private init(_ picker: UIDocumentPickerViewController, _ picked: @escaping ([URL]) -> Void) {
        self.picker = picker
        self.picked = picked
        super.init()
        picker.delegate = self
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

    /// Only after iOS has said the screen is done, so this can never cut it short.
    private func finish(_ urls: [URL]) {
        Task {
            for _ in 0..<50 where picker.presentingViewController != nil { try? await Task.sleep(for: .milliseconds(60)) }
            // Locked or replaced meanwhile: the window is already gone, and so is the library.
            guard Self.current === self else { return }
            Self.close()
            if urls.isEmpty { cancelled?() } else { picked(urls) }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish([]) }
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
