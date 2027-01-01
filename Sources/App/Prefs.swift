import Foundation

/// Keys for @AppStorage. Nothing in here says what the app really is.
enum Prefs {
    static let lockDelay = "lockDelay"          // seconds, 0 = right away
    static let needsEquals = "needsEquals"      // open on "=" instead of on the last digit
    static let lockFaceDown = "lockFaceDown"
    static let quickUnlock = "quickUnlock"      // Face ID by holding a key
    static let holdKey = "holdKey"              // a HoldKey
    static let holdSeconds = "holdSeconds"
    static let holdOnZero = "holdOnZero"        // only while the calculator shows 0
    static let muted = "muted"
    static let autoplay = "autoplay"
    static let loop = "loop"
    static let afterImport = "afterImport"      // ask, remove, keep
    static let columns = "columns"
    static let wholeThumbs = "wholeThumbs"      // grid shows whole pictures instead of squares
    static let skipsCopies = "skipsCopies"      // don't import what is already here
    static let readsText = "readsText"          // find photos by the words in them
    static let shakeLock = "shakeLock"
    static let askedPermissions = "askedPermissions"    // the page that asks for everything was shown
    static let askedFaceID = "askedFaceID"

    // Viewer
    static let fitVideos = "fitVideos"          // shrink to fit between the bars while they show
    static let fitPhotos = "fitPhotos"
    static let clearBars = "clearBars"
    static let showsStrip = "showsStrip"
    static let skipSeconds = "skipSeconds"
    static let resumes = "resumes"              // long videos continue where they stopped
    static let slideSeconds = "slideSeconds"
    static let slideShuffle = "slideShuffle"
    static let slideRepeat = "slideRepeat"

    static func register() {
        UserDefaults.standard.register(defaults: [
            lockDelay: 0, needsEquals: false, lockFaceDown: false, quickUnlock: false,
            holdKey: HoldKey.equals.rawValue, holdSeconds: 0.6, holdOnZero: false,
            muted: true, autoplay: true, loop: true, afterImport: "ask", columns: 3,
            wholeThumbs: false, skipsCopies: true, readsText: true, shakeLock: false,
            fitVideos: true, fitPhotos: true, clearBars: true, showsStrip: true, skipSeconds: 10, resumes: true,
            slideSeconds: 4, slideShuffle: false, slideRepeat: false,
        ])
    }

    static func bool(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func int(_ key: String) -> Int { UserDefaults.standard.integer(forKey: key) }
}
