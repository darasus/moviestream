import XCTest

// Run with the isolated server started by scripts/test-ios.sh.
final class ClientUITests: XCTestCase {
    func testLibraryAndPlayer() {
        continueAfterFailure = false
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
        movie.tap()
        let play = app.buttons["play-title"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        let close = app.buttons["Close player"]
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        sleep(3)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        close.tap()
        XCTAssertTrue(play.waitForExistence(timeout: 5))
    }
}
