import XCTest

final class FlowTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func pad(_ code: String) { for c in code { app.buttons["pad.\(c)"].tap() } }
    private func keys(_ names: String...) { for n in names { app.buttons["key.\(n)"].tap() } }
    private func type(_ code: String) { for c in code { app.buttons["key.\(c)"].tap() } }
    private var display: String { app.staticTexts["display"].label }
    private var cells: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "cell") }

    private func setUpCode(_ code: String, _ extra: String..., permissions: Bool = false) {
        app.launchArguments = ["-reset", "-demo"] + extra + (permissions ? [] : ["-skip-permissions"])
        app.launch()
        XCTAssertTrue(app.buttons["pad.1"].waitForExistence(timeout: 20))
        shot("01-setup")
        app.buttons["\(code.count) digits"].tap()
        pad(code)
        XCTAssertTrue(app.staticTexts["Type It Again"].waitForExistence(timeout: 5))
        pad(code)
        if permissions { allowEverything() }
        XCTAssertTrue(app.buttons["setup.done"].waitForExistence(timeout: 10))
        shot("02-setup-done")
        app.buttons["setup.done"].tap()
        XCTAssertTrue(app.buttons["key.7"].waitForExistence(timeout: 5))
    }

    /// Says yes to every question iOS asks.
    private func allowEverything() {
        XCTAssertTrue(app.buttons["permissions.continue"].waitForExistence(timeout: 90))
        sleep(1)
        shot("80-permissions")
        app.buttons["permissions.continue"].tap()
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let yes = board.buttons.matching(NSPredicate(format: "label IN {'Allow Full Access', 'Allow', 'OK'}")).firstMatch
        var questions = 0
        let start = Date()
        while app.buttons["permissions.continue"].exists, Date().timeIntervalSince(start) < 60 {
            guard yes.waitForExistence(timeout: 2) else { continue }
            questions += 1
            shot("81-question-\(questions)")
            yes.tap()
            sleep(2)
        }
        XCTAssertEqual(questions, 4, "Photos, camera, microphone and Face ID")
        XCTAssertFalse(app.buttons["permissions.continue"].exists, "still asking after a minute")
    }

    private func openLibrary(_ code: String) {
        type(code)
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 90))
    }

    func testGallery() {
        setUpCode("0258")
        keys("7", "multiply", "8", "equals")
        XCTAssertEqual(display, "56")
        type("1234")
        sleep(1)
        XCTAssertEqual(display, "1,234")
        shot("03-calculator")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        shot("04-scientific")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        keys("clear")
        openLibrary("0258")
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 10))
        sleep(2)
        shot("05-library")

        // Photo, then swipe to the video, which has to start by itself.
        cells.element(boundBy: 0).tap()
        let position = app.staticTexts["viewer.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertTrue(position.label.contains("1 of 40"), position.label)
        sleep(1)
        shot("06-photo")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        sleep(1)
        shot("06b-photo-full")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        app.swipeLeft()
        let time = app.staticTexts["video.time"]
        XCTAssertTrue(time.waitForExistence(timeout: 5))
        XCTAssertTrue(position.label.contains("2 of 40"), position.label)
        expectation(for: NSPredicate(format: "label != '0:00'"), evaluatedWith: time)
        waitForExpectations(timeout: 8)
        shot("07-video-playing")
        app.buttons["video.toggle"].tap()
        app.otherElements["video.scrub"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        sleep(1)
        XCTAssertTrue(["0:04", "0:05"].contains(time.label), time.label)
        shot("08-video-scrubbed")

        app.swipeLeft()
        app.swipeLeft()
        sleep(1)
        XCTAssertTrue(position.label.contains("4 of 40"), position.label)
        shot("09-live")
        app.swipeLeft()
        sleep(1)
        shot("10-gif")
        // Double tap zooms, and swiping back still works after zooming out.
        app.swipeLeft()
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        sleep(1)
        shot("11-zoomed")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        sleep(1)
        if !position.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); sleep(1) }
        XCTAssertTrue(position.label.contains("6 of 40"), position.label)
        app.buttons["More"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() // also a menu
        XCTAssertTrue(app.buttons["Viewer Settings"].waitForExistence(timeout: 5))
        shot("11b-viewer-menu")
        app.buttons["Viewer Settings"].tap()
        XCTAssertTrue(app.switches["Shrink Videos"].waitForExistence(timeout: 5))
        sleep(1)
        shot("11c-viewer-settings")
        app.buttons["Done"].tap()
        sleep(1)
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.buttons["Turn Right"].waitForExistence(timeout: 5))
        sleep(1)
        app.buttons["Turn Right"].tap()
        app.buttons["1:1"].tap()
        sleep(1)
        shot("11d-editor-crop")
        app.buttons["Filters"].tap()
        app.buttons["Noir"].tap()
        sleep(1)
        shot("11e-editor-filter")
        app.buttons["Save Copy"].tap()
        XCTAssertTrue(app.buttons["Info"].waitForExistence(timeout: 10))
        sleep(2)
        app.buttons["Info"].tap()
        XCTAssertTrue(app.staticTexts["Dimensions"].waitForExistence(timeout: 5))
        shot("12-info")
        app.buttons["Done"].tap()
        sleep(1)
        app.buttons["Delete"].tap()
        sleep(1)
        XCTAssertTrue(position.label.contains("6 of 39"), position.label)

        // Pull down to close.
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        middle.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
        XCTAssertTrue(position.waitForNonExistence(timeout: 5))
        cells.element(boundBy: 0).tap()
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertTrue(position.label.contains("of 40"), "the edited copy is there: \(position.label)")
        app.buttons["viewer.back"].tap()
        XCTAssertTrue(position.waitForNonExistence(timeout: 5))

        app.buttons["Select"].firstMatch.tap()
        let a = cells.element(boundBy: 0).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let b = cells.element(boundBy: 2).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        a.press(forDuration: 0.05, thenDragTo: b)
        sleep(1)
        shot("13-selecting")
        XCTAssertTrue(app.staticTexts["3 Selected"].exists)
        app.buttons["Done"].tap()

        app.tabBars.buttons["Albums"].tap()
        sleep(1)
        shot("14-albums")
        app.tabBars.buttons["Settings"].tap()
        sleep(1)
        shot("15-settings")
        app.tabBars.buttons["Library"].tap()
        app.buttons["lock"].tap()
        XCTAssertTrue(app.buttons["key.7"].waitForExistence(timeout: 5))
        XCTAssertEqual(display, "0")
    }

    private func inPicker(_ name: String) -> XCUIElement {
        app.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", name, name)).firstMatch
    }

    /// Goes to On My iPhone in the Files screen, wherever it opened.
    private func find(_ name: String) -> XCUIElement {
        let item = inPicker(name)
        if !item.waitForExistence(timeout: 10) {
            for place in ["Browse", "On My iPhone"] {
                let step = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", place)).firstMatch
                if !item.exists, step.waitForExistence(timeout: 5) { step.tap(); sleep(2) }
            }
        }
        XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
        sleep(6)
        XCTAssertTrue(item.exists, "the Files screen closed by itself")
        return item
    }

    private func addMenu(_ choice: String) {
        sleep(2)
        // XCTest finds no hit point for a menu in the toolbar, so tap where it is.
        app.buttons["add"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons[choice].waitForExistence(timeout: 5))
        sleep(1)
        app.buttons[choice].tap()
    }

    /// A signature that can't open folders: the app explains, and takes the zip and single files instead.
    func testZipImport() {
        setUpCode("0258", "-foreign-signature")
        openLibrary("0258")
        addMenu("Import Folder as Album")
        XCTAssertTrue(app.alerts["Import a Folder"].waitForExistence(timeout: 5))
        shot("40-zip-help")
        app.alerts.buttons["Choose Zip"].tap()
        let zip = find("Holiday")
        shot("41-zip-picker")
        zip.tap()
        let finished = app.alerts["Import finished"]
        if app.buttons["Open"].firstMatch.waitForExistence(timeout: 4) { app.buttons["Open"].firstMatch.tap() }
        XCTAssertTrue(finished.waitForExistence(timeout: 20))
        shot("42-zip-finished")
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '3 items are now hidden here, in 2 new albums.'")).firstMatch.exists)
        app.alerts.buttons["OK"].tap()

        XCTAssertTrue(photos.contains { pickPhoto($0) })
        cells.element(boundBy: 0).tap()
        let position = app.staticTexts["viewer.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertTrue(position.label.contains("of 44"), position.label)
        shot("44-file-imported")
    }

    /// Picks a photo in Files. Returns false if iOS never handed it over.
    ///
    /// The simulator asks the Mac it runs on to look files up (FileProvider.sim2host), and for some files that fails:
    /// "Cannot get URL for item ID" in the system log, and Open does nothing. It happens to a photo in a fresh app
    /// that has touched no files, so it isn't the app's doing. Phones don't have that step.
    private func pickPhoto(_ name: String) -> Bool {
        addMenu("Choose Files")
        find(name).tap()
        XCTAssertTrue(app.buttons["Open"].firstMatch.waitForExistence(timeout: 4))
        app.buttons["Open"].firstMatch.tap()
        let asked = Date()
        while inPicker(name).exists, Date().timeIntervalSince(asked) < 12 { usleep(500_000) }
        let opened = !inPicker(name).exists
        print("note: \(name) \(opened ? "opened" : "was never handed over") after \(Int(Date().timeIntervalSince(asked))) s")
        if !opened {
            app.buttons["Deselect All"].firstMatch.tap()
            sleep(1)
            app.buttons["Cancel"].firstMatch.tap()
        }
        sleep(3)
        return opened
    }

    private let photos = ["cp-", "sips2-", "cat-", "sips-", "moved-", "cat2-", "extra1-", "extra2-"]

    /// Files one after another, also after one that didn't open. Every one that opens has to arrive.
    func testFilesAgain() {
        setUpCode("0258")
        openLibrary("0258")
        var added = 0
        for name in photos where added < 3 {
            if pickPhoto(name) { added += 1 }
            XCTAssertFalse(app.alerts.firstMatch.exists)
        }
        XCTAssertEqual(added, 3)
        cells.element(boundBy: 0).tap()
        let position = app.staticTexts["viewer.position"]
        XCTAssertTrue(position.waitForExistence(timeout: 5))
        XCTAssertTrue(position.label.contains("of 43"), position.label)
        shot("71-picked")
    }

    /// The workflow puts "Holiday" (2 photos, and 1 more in "Beach") in the simulator's Files app first.
    func testFolderImport() {
        setUpCode("0258")
        openLibrary("0258")
        sleep(2)
        // XCTest finds no hit point for a menu in the toolbar, so tap where it is.
        app.buttons["add"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let choice = app.buttons["Import Folder as Album"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        sleep(1)
        shot("30-add-menu")
        choice.tap()
        let holiday = app.cells.matching(NSPredicate(format: "label BEGINSWITH 'Holiday' OR identifier BEGINSWITH 'Holiday'")).firstMatch
        if !holiday.waitForExistence(timeout: 15) {
            shot("31-picker-elsewhere")
            for name in ["Browse", "On My iPhone"] {
                let step = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
                if !holiday.exists, step.waitForExistence(timeout: 5) { step.tap(); sleep(2) }
            }
        }
        shot("32-picker")
        XCTAssertTrue(holiday.waitForExistence(timeout: 10), app.debugDescription)
        holiday.tap()
        sleep(2)
        shot("33-picker-folder")
        app.buttons["Open"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Import finished"].waitForExistence(timeout: 30))
        shot("34-import-finished")
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '3 items are now hidden here, in 2 new albums.'")).firstMatch.exists)
        app.alerts.buttons["OK"].tap()
        app.tabBars.buttons["Albums"].tap()
        XCTAssertTrue(app.staticTexts["Holiday"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Beach"].exists)
        sleep(1)
        shot("35-albums")
    }

    private let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")

    private func inFiles(_ name: String) -> XCUIElement {
        files.cells.matching(NSPredicate(format: "label BEGINSWITH %@ OR identifier BEGINSWITH %@", name, name)).firstMatch
    }

    /// Copies the Holiday folder in the Files app.
    private func copyHoliday() {
        files.launch()
        if !inFiles("Holiday").waitForExistence(timeout: 10) {
            for place in ["Browse", "Browse", "On My iPhone"] where !inFiles("Holiday").exists {
                let step = files.descendants(matching: .any).matching(NSPredicate(format: "label == %@", place)).firstMatch
                if step.waitForExistence(timeout: 5) { step.tap(); sleep(2) }
            }
        }
        shot("50-files")
        XCTAssertTrue(inFiles("Holiday").waitForExistence(timeout: 10), files.debugDescription)
        inFiles("Holiday").press(forDuration: 1.5)
        XCTAssertTrue(files.buttons["Copy"].waitForExistence(timeout: 5))
        files.buttons["Copy"].tap()
        sleep(2)
    }

    private func allowPaste() {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if board.buttons["Allow Paste"].waitForExistence(timeout: 5) { board.buttons["Allow Paste"].tap() }
    }

    /// Copy a folder in Files, then paste it in the app.
    func testFolderPaste() {
        setUpCode("0258", "-foreign-signature")
        copyHoliday()
        XCTAssertFalse(inFiles("Calculator").exists, "Files must not show the app unless Folder in Files is on")
        app.activate()
        XCTAssertTrue(app.buttons["key.7"].waitForExistence(timeout: 10))
        openLibrary("0258")
        addMenu("Import Folder as Album")
        XCTAssertTrue(app.alerts["Import a Folder"].waitForExistence(timeout: 5))
        sleep(1)
        shot("51-folder-help")
        app.alerts.buttons["Paste Folder"].tap()
        allowPaste()
        XCTAssertTrue(app.alerts["Import finished"].waitForExistence(timeout: 30))
        shot("52-pasted")
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '3 items are now hidden here, in 2 new albums.'")).firstMatch.exists)
    }

    /// Put a folder in the app's own folder in Files.
    func testFolderDrop() {
        setUpCode("0258", "-foreign-signature")
        openLibrary("0258")
        app.tabBars.buttons["Settings"].tap()
        let toggle = app.switches["Folder in Files"]
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        sleep(1)
        toggle.switches.firstMatch.tap()
        sleep(1)
        shot("49-folder-on")
        copyHoliday()
        XCTAssertTrue(inFiles("Calculator").waitForExistence(timeout: 10), files.debugDescription)
        inFiles("Calculator").tap()
        XCTAssertTrue(inFiles("Import").waitForExistence(timeout: 10), files.debugDescription)
        inFiles("Import").tap()
        sleep(2)
        files.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.5)
        shot("53-files-calculator")
        XCTAssertTrue(files.descendants(matching: .any).matching(NSPredicate(format: "label == 'Paste'")).firstMatch.waitForExistence(timeout: 5), files.debugDescription)
        files.descendants(matching: .any).matching(NSPredicate(format: "label == 'Paste'")).firstMatch.tap()
        sleep(4)
        shot("54-dropped")
        app.activate()
        XCTAssertTrue(app.buttons["key.7"].waitForExistence(timeout: 10))
        openLibrary("0258")
        XCTAssertTrue(app.alerts["Import from Files?"].waitForExistence(timeout: 10))
        shot("55-drop-question")
        app.alerts.buttons["Import and Remove"].tap()
        XCTAssertTrue(app.alerts["Import finished"].waitForExistence(timeout: 30))
        shot("56-drop-finished")
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '3 items are now hidden here, in 2 new albums.'")).firstMatch.exists)
    }

    /// Backs up to Files and restores from there, through the real Files screens.
    func testBackup() {
        setUpCode("0258")
        openLibrary("0258")
        app.tabBars.buttons["Settings"].tap()
        let make = app.buttons["Back Up Library…"], restore = app.buttons["Restore from Backup…"]
        for _ in 0..<8 where !(restore.exists && restore.isHittable) { app.swipeUp() }
        sleep(1)
        shot("60-settings-backup")
        make.tap()
        XCTAssertTrue(app.secureTextFields["backup.password"].waitForExistence(timeout: 5))
        app.secureTextFields["backup.password"].tap()
        app.secureTextFields["backup.password"].typeText("horse123")
        app.secureTextFields["backup.again"].tap()
        app.secureTextFields["backup.again"].typeText("horse123")
        shot("61-password")
        app.navigationBars["Back Up"].buttons["Back Up"].tap()
        let save = app.buttons.matching(NSPredicate(format: "label == 'Save' OR label == 'Move' OR label == 'Copy' OR label == 'Open'")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 60), app.debugDescription)
        sleep(4)
        shot("62-save")
        if !save.isEnabled {
            let here = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'On My iPhone'")).firstMatch
            if here.waitForExistence(timeout: 5) { here.tap(); sleep(2) }
        }
        save.tap()
        sleep(4)
        shot("63-saved")
        restore.tap()
        find("Calculator 20").tap()
        XCTAssertTrue(app.secureTextFields["backup.password"].waitForExistence(timeout: 15), app.debugDescription)
        app.secureTextFields["backup.password"].tap()
        app.secureTextFields["backup.password"].typeText("horse123")
        app.navigationBars["Restore"].buttons["Restore"].tap()
        XCTAssertTrue(app.alerts["Restore finished"].waitForExistence(timeout: 60))
        shot("64-restored")
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '40 were already here'")).firstMatch.exists)
    }

    /// Says yes to all permissions during setup, then opens with Face ID. The workflow keeps showing a matching face.
    func testPermissionsAndFaceID() {
        setUpCode("0258", permissions: true)
        openLibrary("0258")
        XCTAssertFalse(app.buttons["permissions.continue"].waitForExistence(timeout: 3), "only asked once")
        app.tabBars.buttons["Settings"].tap()
        let toggle = app.switches["Open with Face ID"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.switches.firstMatch.tap()
        sleep(1)
        let hold = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hold For'")).firstMatch
        XCTAssertTrue(hold.waitForExistence(timeout: 5), app.debugDescription)
        hold.tap()
        XCTAssertTrue(app.buttons["2 seconds"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["2 seconds"].tap()
        sleep(1)
        app.switches["Only When It Shows 0"].switches.firstMatch.tap()
        sleep(1)
        shot("82-face-settings")
        let permissions = app.buttons["Permissions"]
        for _ in 0..<8 where !(permissions.exists && permissions.isHittable) { app.swipeUp() }
        sleep(1)
        permissions.tap()
        XCTAssertTrue(app.navigationBars["Permissions"].waitForExistence(timeout: 5))
        sleep(1)
        shot("83-permission-settings")
        app.tabBars.buttons["Library"].tap()
        app.buttons["lock"].tap()

        let equals = app.buttons["key.equals"], library = app.navigationBars["Library"]
        XCTAssertTrue(equals.waitForExistence(timeout: 5))
        equals.press(forDuration: 1)
        XCTAssertFalse(library.waitForExistence(timeout: 5), "1 second is too short")
        type("5")
        equals.press(forDuration: 3)
        XCTAssertFalse(library.waitForExistence(timeout: 5), "it shows 5")
        keys("clear")
        XCTAssertEqual(display, "0")
        equals.press(forDuration: 3)
        XCTAssertTrue(library.waitForExistence(timeout: 20))
        shot("84-opened-with-face")
    }

    /// A library from before the permissions page existed: it's asked in there, once, and nothing gets locked or lost.
    func testPermissionsAfterUpdating() {
        setUpCode("0258")
        app.terminate()
        app.launchArguments = ["-demo", "-askedPermissions", "NO"]
        app.launch()
        XCTAssertTrue(app.buttons["key.7"].waitForExistence(timeout: 20))
        type("0258")
        allowEverything()
        sleep(2)
        shot("85-after-update")
        XCTAssertTrue(app.navigationBars["Library"].exists)
        cells.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["viewer.position"].waitForExistence(timeout: 5))
    }

    func testDecoyLockingAndRelaunch() {
        setUpCode("258013")
        openLibrary("258013")
        app.tabBars.buttons["Settings"].tap()
        let decoy = app.buttons["Set Up Decoy Library"]
        for _ in 0..<4 where !decoy.isHittable { app.swipeUp() }
        decoy.tap()
        XCTAssertTrue(app.buttons["pad.1"].waitForExistence(timeout: 5))
        app.buttons["4 digits"].tap()
        pad("2580") // also the start of the real code
        XCTAssertTrue(app.staticTexts["Type It Again"].waitForExistence(timeout: 5))
        pad("2580")
        XCTAssertTrue(app.buttons["pad.1"].waitForNonExistence(timeout: 10))

        // Leaving the app locks it.
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        XCTAssertTrue(app.buttons["key.7"].waitForExistence(timeout: 5))

        openLibrary("2580")
        XCTAssertTrue(app.staticTexts["Nothing Hidden Yet"].waitForExistence(timeout: 5))
        shot("20-decoy")
        app.tabBars.buttons["Settings"].tap()
        XCTAssertFalse(app.buttons["Remove Decoy Library"].exists)

        // Everything is still there after the app is killed, and the longer code still wins.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(app.buttons["key.7"].waitForExistence(timeout: 20))
        openLibrary("258013")
        XCTAssertTrue(cells.firstMatch.waitForExistence(timeout: 10))
        shot("21-relaunched")
    }
}
