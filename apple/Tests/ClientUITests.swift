import XCTest

// Run with the isolated server started by scripts/test-ios.sh.
final class ClientUITests: XCTestCase {
    func testLibraryAndPlayer() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-server", "none"]
        app.launch()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("127.0.0.1:18765")
        app.buttons["Connect"].tap()
        let feature = app.buttons["featured-info"]
        XCTAssertTrue(feature.waitForExistence(timeout: 10))
        XCTAssertTrue(feature.label.contains("Horizon"))
        let movie = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'continue-' AND label CONTAINS 'Horizon'")).firstMatch
        XCTAssertTrue(movie.waitForExistence(timeout: 10))
        let count = app.staticTexts["catalog-count"]
        for status in ["Watched", "Unwatched", "All"] {
            let tab = app.buttons[status]
            tab.tap()
            XCTAssertTrue(tab.isSelected)
            XCTAssertEqual(count.label, status == "Watched" ? "0" : "1")
            XCTAssertTrue(feature.label.contains("Horizon"))
            XCTAssertTrue(movie.exists)
        }
        movie.tap()
        let play = app.buttons["play-title"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        sleep(3)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.buttons["Close player"].exists)
        // AVKit uses the fullscreen button to dismiss playback on older iOS releases.
        let dismiss = NSPredicate(format: "identifier IN %@", ["Close Button", "Fullscreen Button"])
        let close = app.buttons.matching(dismiss).firstMatch
        if !close.exists || !close.isHittable { app.tap() }
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.tap()
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(play.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }
}
