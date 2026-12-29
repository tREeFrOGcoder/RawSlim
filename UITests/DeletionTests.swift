import XCTest

/// Goes through the app the way a person does. Expects RAW photos in the simulator's library.
final class DeletionTests: XCTestCase {
    @MainActor func testConvertThenDeleteTheOriginals() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let button = { (start: String) in app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
        let convert = button("Convert all"), delete = button("Delete"), remove = button("Remove")
        let row = { (start: String) in app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
        let photos = row("RAW photos"), copies = row("Converted and checked")   // counts only copies that are in the library
        XCTAssert(convert.waitForExistence(timeout: 60))
        XCTAssert(app.descendants(matching: .any)["Privacy Policy"].firstMatch.exists || { app.swipeUp(); return app.descendants(matching: .any)["Privacy Policy"].firstMatch.exists }())
        app.swipeDown()
        picture("1 ready")
        if convert.isEnabled { convert.tap() }
        waitUntil { convert.exists && !convert.isEnabled && delete.isEnabled }
        picture("2 converted")

        // One copy turns out to be bad: it goes, its original stays, and the copy is made again.
        let found = photos.label, checked = delete.label
        try markOneCopyAsBad()
        app.terminate()
        app.launch()
        XCTAssert(remove.waitForExistence(timeout: 60))
        XCTAssert(remove.label.hasPrefix("Remove 1 copy ") && delete.label != checked)
        XCTAssert(app.staticTexts["Copy differs from the original"].firstMatch.exists)
        picture("3 bad copy")
        remove.tap()
        allowTheSystemToDelete()
        waitUntil { !remove.exists && convert.exists && convert.isEnabled }
        app.terminate()   // so that the app looks through the library again
        app.launch()
        XCTAssert(convert.waitForExistence(timeout: 60))
        XCTAssertEqual(photos.label, found, "every original is still there")
        XCTAssertEqual(convert.label, "Convert all 1 photo")
        convert.tap()
        waitUntil { convert.exists && !convert.isEnabled && delete.isEnabled }
        XCTAssertEqual(delete.label, checked)
        picture("4 made again")

        let made = copies.label
        XCTAssertFalse(made.hasPrefix("Converted and checked, 0"))
        delete.tap()
        let yes = app.buttons["Yes, delete the originals"].firstMatch
        XCTAssert(yes.waitForExistence(timeout: 10))
        picture("5 app asks")
        yes.tap()
        allowTheSystemToDelete()
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'moved to Recently Deleted'")).firstMatch.waitForExistence(timeout: 60))
        XCTAssertEqual([convert.label, delete.label], ["Convert all photos", "Delete checked originals"])
        XCTAssertFalse(convert.isEnabled || delete.isEnabled)
        XCTAssert(app.staticTexts["RAW photos, 0 · 0 bytes"].exists, "no RAW photos are left")
        XCTAssertEqual(copies.label, made, "every copy is still there")
        picture("6 deleted")
    }

    /// The system asks once more, outside the app.
    @MainActor private func allowTheSystemToDelete() {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Delete"].firstMatch
        XCTAssert(system.waitForExistence(timeout: 20))
        picture("the system asks")
        system.tap()
    }

    @MainActor private func waitUntil(_ condition: @escaping @MainActor () -> Bool) {
        wait(for: [expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated(condition) }, evaluatedWith: nil)], timeout: 300)
    }

    /// Adds a line to the app's progress record.
    private func markOneCopyAsBad() throws {
        let journal = try XCTUnwrap(AppFiles.journal())
        var text = try String(contentsOf: journal, encoding: .utf8)
        let last = try XCTUnwrap(text.split(separator: "\n").last)
        XCTAssert(last.contains(#""state":"verified""#))
        text += last.replacing(#""state":"verified""#, with: #""state":"failed""#).replacing(#""problems":[]"#, with: #""problems":["greyer than the original"]"#) + "\n"
        try text.write(to: journal, atomically: true, encoding: .utf8)
    }
}
