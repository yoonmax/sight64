import XCTest

/// UI tests for the iOS app. These require Xcode and an iOS Simulator; they
/// have not been executed in the Command-Line-Tools-only environment the
/// project was built in (see README ▸ Status).
final class Sight64UITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testHomeShowsBrandAndSources() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["sight64"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Start analysis"].exists || app.buttons["Choose photo"].exists)
        XCTAssertTrue(app.staticTexts["Photo"].exists)
        XCTAssertTrue(app.staticTexts["Recorded video"].exists)
    }

    func testManualBoardAnalysisProducesRecommendation() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Analyze a position by hand"].tap()
        app.buttons["Analyze"].tap()
        let rec = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Recommended move'")).firstMatch
        XCTAssertTrue(rec.waitForExistence(timeout: 15))
    }

    func testSettingsPersistMuteToggle() {
        let app = XCUIApplication()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        let mute = app.switches["Mute"]
        XCTAssertTrue(mute.waitForExistence(timeout: 5))
        let before = mute.value as? String
        mute.tap()
        app.terminate()
        app.launch()
        app.tabBars.buttons["Settings"].tap()
        XCTAssertNotEqual(app.switches["Mute"].value as? String, before)
    }

    func testManualCorrectionPalette() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Analyze a position by hand"].tap()
        app.buttons["Board options"].tap()
        app.buttons["Edit position"].tap()
        app.buttons["e2, white pawn"].tap()
        app.buttons["Clear square"].tap()
        XCTAssertTrue(app.buttons["e2, empty"].exists)
    }
}
