import Foundation

/// Keys for @AppStorage. Nothing in here says what the app really is.
enum Prefs {
    static let lockDelay = "lockDelay"          // seconds, 0 = right away
    static let needsEquals = "needsEquals"      // open on "=" instead of on the last digit
    static let lockFaceDown = "lockFaceDown"
    static let quickUnlock = "quickUnlock"      // Face ID by holding "="
    static let muted = "muted"
    static let autoplay = "autoplay"
    static let loop = "loop"
    static let afterImport = "afterImport"      // ask, remove, keep
    static let columns = "columns"

    static func register() {
        UserDefaults.standard.register(defaults: [
            lockDelay: 0, needsEquals: false, lockFaceDown: false, quickUnlock: false,
            muted: true, autoplay: true, loop: true, afterImport: "ask", columns: 3,
        ])
    }

    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
}
