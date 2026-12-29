import XCTest

/// Not tests: they take the pictures for the App Store and go through the app for the reviewer's video. Only run when RAWSLIM_SCREENSHOTS is set.
final class StorePictures: XCTestCase {
    /// Deletes the RAW photos in the simulator. Record it with `xcrun simctl io <simulator> recordVideo review.mp4`.
    @MainActor func testShowTheWholeFlow() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RAWSLIM_SCREENSHOTS"] == nil, "RAWSLIM_SCREENSHOTS is not set")
        if let journal = try AppFiles.journal() { try FileManager.default.removeItem(at: journal) }   // start over
        let app = XCUIApplication(), system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let button = { (start: String) in app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
        XCTAssert(button("Convert all").waitForExistence(timeout: 60))
        sleep(3)
        button("Convert all").tap()
        wait(for: [expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { button("Delete").exists && button("Delete").isEnabled } }, evaluatedWith: nil)], timeout: 120)
        sleep(3)
        button("Delete").tap()
        XCTAssert(app.buttons["Yes, delete the originals"].firstMatch.waitForExistence(timeout: 10))
        sleep(3)
        app.buttons["Yes, delete the originals"].firstMatch.tap()
        XCTAssert(system.buttons["Delete"].firstMatch.waitForExistence(timeout: 20))
        sleep(2)
        system.buttons["Delete"].firstMatch.tap()
        XCTAssert(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'moved to Recently Deleted'")).firstMatch.waitForExistence(timeout: 60))
        sleep(3)
    }

    @MainActor func testTakePictures() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["RAWSLIM_SCREENSHOTS"] == nil, "RAWSLIM_SCREENSHOTS is not set")
        for (language, locale, convertAll, delete) in [("en", "en_US", "Convert all", "Delete"), ("zh-Hans", "zh_CN", "转换全部", "删除")] {
            if let journal = try AppFiles.journal() { try FileManager.default.removeItem(at: journal) }   // start over
            let app = XCUIApplication()
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
            app.launch()
            let button = { (start: String) in app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch }
            XCTAssert(button(convertAll).waitForExistence(timeout: 60))
            picture("\(language) 1 ready")
            button(convertAll).tap()
            let bar = app.progressIndicators.firstMatch
            wait(for: [expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { bar.exists && (Int((bar.value as? String ?? "").filter(\.isNumber)) ?? 0) >= 45 } }, evaluatedWith: nil)], timeout: 120)
            picture("\(language) 2 converting")
            wait(for: [expectation(for: NSPredicate { _, _ in MainActor.assumeIsolated { button(delete).exists && button(delete).isEnabled } }, evaluatedWith: nil)], timeout: 120)
            picture("\(language) 3 converted")
            app.terminate()
        }
    }
}
