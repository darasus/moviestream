import XCTest

// Run with the isolated server started by scripts/test-ios.sh.
final class ClientUITests: XCTestCase {
    private func setWatched(_ watched: Bool, id: String) throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18765/api/movies/\(id)/progress"))
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "position": watched ? 0 : 20, "duration": 90, "watched": watched
        ])
        let saved = expectation(description: "Update test library")
        URLSession.shared.dataTask(with: request) { _, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            saved.fulfill()
        }.resume()
        wait(for: [saved], timeout: 5)
    }

    func testLibraryAndPlayer() throws {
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
        let searchButton = app.buttons["Search"]
        let headerY = searchButton.frame.midY
        let featureY = feature.frame.midY
        let drag = app.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.38))
        drag.press(forDuration: 0.1, thenDragTo: drag.withOffset(CGVector(dx: 0, dy: -130)),
                   withVelocity: .slow, thenHoldForDuration: 0.4)
        XCTAssertLessThan(feature.frame.midY, featureY - 40)
        XCTAssertEqual(searchButton.frame.midY, headerY, accuracy: 1)
        XCTAssertTrue(searchButton.isHittable)
        XCTAssertTrue(app.buttons["Settings"].isHittable)
        let scrolled = XCTAttachment(screenshot: app.screenshot())
        scrolled.name = "Library under the translucent header"
        scrolled.lifetime = .keepAlways
        add(scrolled)
        drag.press(forDuration: 0.1, thenDragTo: drag.withOffset(CGVector(dx: 0, dy: 140)),
                   withVelocity: .slow, thenHoldForDuration: 0.4)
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
        app.buttons["Search"].tap()
        let search = app.textFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.typeText("Other")
        XCTAssertEqual(count.label, "0")
        app.buttons["Close search"].tap()
        XCTAssertTrue(movie.waitForExistence(timeout: 3))

        // Change only the server. An unarmed pull must leave the local shelf intact.
        let id = String(movie.identifier.dropFirst("continue-".count))
        try setWatched(true, id: id)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.27))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 48)))
        XCTAssertFalse(movie.waitForNonExistence(timeout: 1))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 210)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(movie.waitForNonExistence(timeout: 5))
        app.buttons["Watched"].tap()
        XCTAssertEqual(count.label, "1")
        app.buttons["All"].tap()

        try setWatched(false, id: id)
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["MovieStream QA"].waitForExistence(timeout: 5))
        app.buttons["Switch Server"].tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.buttons["Cancel server switch"].tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["MovieStream QA"].exists)
        XCTAssertTrue(app.buttons["Disconnect"].exists)
        app.buttons["Refresh Library"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(movie.waitForExistence(timeout: 5))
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
