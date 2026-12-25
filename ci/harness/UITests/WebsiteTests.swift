// Drives the app each added website gets a copy of (WebsiteApp), over the small website in ci/harness/Site.
import XCTest

final class WebsiteTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication(bundleIdentifier: "io.github.seifonyx.tandem.site")
    }

    override func tearDown() { app.terminate() }

    /// Every test has a website of its own, so nothing is left from the last one.
    private func open(_ address: String? = nil) {
        app.launchEnvironment["TDWebsiteAddress"] = address ?? "http://localhost:8765/index.html?t=\(UUID().uuidString)"
        app.launch()
    }

    private func text(_ start: String) -> String {
        app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch.label
    }

    private var scrolled: Int { Int(text("at ").dropFirst(3)) ?? -1 }

    private func waitFor(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.webViews.staticTexts[label].waitForExistence(timeout: 20), "no \(label)", file: file, line: line)
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A finger from the left edge to the right, as slow, as usual and as fast.
    private func goBack(_ when: String, line: UInt = #line) {
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6))
        for (start, velocity) in [(0.0, XCUIGestureVelocity.default), (0.004, .slow), (0.01, .fast)] {
            app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.6))
                .press(forDuration: 0.03, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: 0)
            if app.webViews.staticTexts["page one"].waitForExistence(timeout: 6) {
                print("went back \(when) from \(start) at \(velocity.rawValue)")
                return
            }
        }
        picture("no way back \(when)")
        XCTFail("no way back \(when): \(text("page ")), \(text("loads ")), \(text("at ")); \(app.staticTexts["probe"].label)", line: line)
    }

    private func goDown() -> Int {
        waitFor("Row 5")
        app.swipeUp()
        app.swipeUp()
        sleep(3)
        let place = scrolled
        XCTAssertGreaterThan(place, 300)
        return place
    }

    func testLeavingItNeverLoadsItAgain() {
        open()
        waitFor("page one")
        app.webViews.links["Second page"].tap()
        waitFor("page two")
        waitFor("loads 2")
        let place = goDown()
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        waitFor("page two")
        XCTAssertEqual(text("loads "), "loads 2")
        XCTAssertEqual(scrolled, place)
        picture("website")
    }

    func testClosedItOpensWhereItWas() {
        open()
        waitFor("page one")
        app.webViews.links["Second page"].tap()
        waitFor("page two")
        let place = goDown()
        app.terminate()
        app.launch()
        waitFor("page two")
        // loaded once more, with what the site had saved still there
        waitFor("loads 3")
        let end = Date().addingTimeInterval(10)
        while abs(scrolled - place) > 5, Date() < end { usleep(200_000) }
        XCTAssertEqual(Double(scrolled), Double(place), accuracy: 5)
        picture("website opened again")
        // and the page before it is still behind it
        goBack("after it was closed")
    }

    /// The same swipe without closing it, so a failure above says whether the history or the swipe is to blame.
    func testASwipeGoesBack() {
        open()
        waitFor("page one")
        app.webViews.links["Second page"].tap()
        waitFor("page two")
        waitFor("Row 5")
        goBack("while open")
    }

    func testLinksToOtherSitesOpenInSafari() {
        open()
        waitFor("page one")
        app.webViews.links["Elsewhere"].tap()
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").wait(for: .runningForeground, timeout: 15))
        app.activate()
        waitFor("page one")
        XCTAssertEqual(text("loads "), "loads 1")
    }

    func testAPageHasToAskBeforeItOpensAnotherSite() {
        open()
        waitFor("page one")
        app.webViews.buttons["Window"].tap()
        XCTAssertTrue(app.buttons["Open"].waitForExistence(timeout: 5))
        picture("website asks")
        XCTAssertEqual(app.state, .runningForeground)
        app.buttons["Open"].tap()
        XCTAssertTrue(XCUIApplication(bundleIdentifier: "com.apple.mobilesafari").wait(for: .runningForeground, timeout: 15))
    }

    func testASiteThatCannotBeReachedSaysSo() {
        open("http://localhost:8799/index.html")
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 20))
        picture("website not reached")
    }
}
