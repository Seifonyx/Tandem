// Drives Tandem's switching with real touches, and checks that the apps never notice it.
import XCTest

final class SwitchingTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launch()
    }

    // MARK: what the harness says

    private var state: String { app.staticTexts["state"].label }

    /// Waits until exactly this app is on screen, filling it, and the others are hidden ("home" for none).
    private func waitFor(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(6)
        var now = ""
        repeat {
            now = state
            let shown = now.split(separator: ";").filter { $0.contains(":shown") }.map { String($0.split(separator: ":")[0]) }
            if !now.contains(":moving"), shown == (name == "home" ? [] : [name]) { return }
            usleep(80_000)
        } while Date() < end
        XCTFail("waited for \(name), it is: \(now)", file: file, line: line)
    }

    private func count(_ what: String, _ name: String) -> Int? {
        guard let part = state.split(separator: ";").first(where: { $0.hasPrefix(name + ":") }),
              let found = part.split(separator: ",").first(where: { $0.hasPrefix(what) }) else { return nil }
        return Int(found.split(separator: " ")[1])
    }

    private func nothingNoticed(_ names: [String], file: StaticString = #filePath, line: UInt = #line) {
        for name in names {
            XCTAssertEqual(count("touches", name), 0, "\(name) was touched by switching: \(state)", file: file, line: line)
            XCTAssertEqual(count("layouts", name), 0, "\(name) had to lay itself out again: \(state)", file: file, line: line)
        }
    }

    private func waitUntil(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ isSo: () -> Bool) {
        let end = Date().addingTimeInterval(8)
        while Date() < end {
            if isSo() { return }
            usleep(80_000)
        }
        XCTFail("waited until \(what), it is: \(state)", file: file, line: line)
    }

    // MARK: what a finger does

    private var handle: XCUIElement { app.buttons["Switch apps"] }

    private func pull(_ part: CGFloat = 0.7, velocity: XCUIGestureVelocity = .default, hold: TimeInterval = 0, toRight: Bool = false) {
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: app.frame.width * part * (toRight ? 1 : -1), dy: 0))
        start.press(forDuration: 0.02, thenDragTo: end, withVelocity: velocity, thenHoldForDuration: hold)
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }

    private func picture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func goHome() {
        handle.tap()
        XCTAssertTrue(app.buttons["All apps"].waitForExistence(timeout: 3))
        app.buttons["All apps"].tap()
        waitFor("home")
    }

    /// Music open behind Browser, which is on screen.
    private func openTwo() {
        app.buttons["Open Music"].tap()
        waitFor("Music")
        pull()
        waitFor("home")
        app.buttons["Open Browser"].tap()
        waitFor("Browser")
        waitUntil("both have started") { self.count("covers", "Music") == 0 && self.count("covers", "Browser") == 0 }
    }

    // MARK: the tests

    func testPullGoesBackAndForthUnnoticed() {
        openTwo()
        picture("app")
        for name in ["Music", "Browser", "Music", "Browser"] {
            pull()
            waitFor(name)
        }
        nothingNoticed(["Music", "Browser"])
    }

    func testShortPullChangesNothing() {
        openTwo()
        pull(0.12, velocity: .slow)
        waitFor("Browser")
        nothingNoticed(["Music", "Browser"])
    }

    func testFlickIsEnough() {
        openTwo()
        pull(0.3, velocity: .fast)
        waitFor("Music")
        nothingNoticed(["Music", "Browser"])
    }

    func testTouchesReachTheAppAtRest() {
        openTwo()
        at(0.5, 0.4).tap()
        at(0.5, 0.75).tap()
        XCTAssertEqual(count("touches", "Browser"), 2)
        XCTAssertEqual(count("touches", "Music"), 0)
    }

    func testSwitcherOpensTheTappedCard() {
        openTwo()
        handle.tap()
        XCTAssertTrue(app.buttons["All apps"].waitForExistence(timeout: 3))
        usleep(700_000)
        picture("switcher")
        at(0.95, 0.5).tap()
        waitFor("Music")
        nothingNoticed(["Music", "Browser"])
    }

    func testWithOneAppOpenATapGoesStraightThere() {
        app.buttons["Open Music"].tap()
        waitFor("Music")
        handle.tap()
        waitFor("home")
        handle.tap()
        waitFor("Music")
        XCTAssertFalse(app.buttons["All apps"].exists)
        // its card is still there for whoever wants to close it
        pull(0.3, velocity: .slow, hold: 1)
        XCTAssertTrue(app.buttons["All apps"].waitForExistence(timeout: 3))
        app.buttons["All apps"].tap()
        waitFor("home")
        nothingNoticed(["Music"])
    }

    func testAnAppThatStartsIsCoveredUntilItIsThere() {
        app.buttons["Open Music"].tap()
        waitUntil("Music had its card, and it is gone") { self.count("covered", "Music") == 1 && self.count("covers", "Music") == 0 }
        waitFor("Music")
        nothingNoticed(["Music"])
    }

    func testAnAppIsToldWhetherItIsBehindAnother() {
        openTwo()
        XCTAssertEqual(count("behind", "Browser"), 0, state)
        XCTAssertEqual(count("behind", "Music"), 1, state)
        pull()
        waitFor("Music")
        waitUntil("Music knows that it is seen") { self.count("behind", "Music") == 0 && self.count("behind", "Browser") == 1 }
    }

    /// Both may rest. Music plays, so only Browser does, and it is back before it is seen again.
    func testAnAppRestsWhileItIsHidden() {
        app.terminate()
        app.launchArguments = ["-TDRestingApps", "(Music, Browser)", "-TDRestPatience", "2"]
        app.launch()
        openTwo()
        XCTAssertEqual(count("rests", "Browser"), 0)
        pull()
        waitFor("Music")
        waitUntil("Browser rests") { self.count("rests", "Browser") == 1 }
        XCTAssertEqual(count("rests", "Music"), 0)
        pull()
        waitFor("Browser")
        waitUntil("Browser is back") { self.count("rests", "Browser") == 0 && self.count("covers", "Browser") == 0 }
        sleep(4)
        XCTAssertEqual(count("rests", "Music"), 0, "Music plays")
        XCTAssertEqual(count("rests", "Browser"), 0)
        nothingNoticed(["Music", "Browser"])
    }

    func testPullAndHoldOpensTheSwitcher() {
        openTwo()
        pull(0.3, velocity: .slow, hold: 1)
        XCTAssertTrue(app.buttons["All apps"].waitForExistence(timeout: 3))
        app.buttons["All apps"].tap()
        waitFor("home")
        // both still open: from home a pull brings the last one back
        pull()
        waitFor("Browser")
        nothingNoticed(["Music", "Browser"])
    }

    func testSwipeUpClosesOnlyThatApp() {
        openTwo()
        handle.tap()
        XCTAssertTrue(app.buttons["All apps"].waitForExistence(timeout: 3))
        usleep(700_000)
        at(0.5, 0.6).press(forDuration: 0.02, thenDragTo: at(0.5, 0.1), withVelocity: .fast, thenHoldForDuration: 0)
        usleep(1_200_000)
        XCTAssertNil(count("touches", "Browser"), "Browser should be closed: \(state)")
        at(0.5, 0.5).tap()
        waitFor("Music")
        nothingNoticed(["Music"])
    }

    func testAnAppThatStopsLeavesTheOthersAlone() {
        openTwo()
        handle.tap()
        app.buttons["All apps"].tap()
        waitFor("home")
        app.buttons["Stop Music"].tap()
        waitFor("home")
        pull()
        waitFor("Browser")
        pull()
        waitFor("home")
        app.buttons["Stop Browser"].tap()
        waitFor("home")
        XCTAssertFalse(handle.isHittable, "the handle should go when nothing is open")
    }

    func testAnAppIOSClosedOpensAgainWhenItIsNext() {
        openTwo()
        goHome()
        app.buttons["Lose Music"].tap()
        pull()
        waitFor("Browser")
        XCTAssertNil(count("opens", "Music"), "Music opened before anyone went to it: \(state)")
        handle.tap()
        XCTAssertTrue(app.buttons["All apps"].waitForExistence(timeout: 3))
        usleep(700_000)
        picture("switcher with a closed app")
        at(0.95, 0.5).tap()
        waitFor("Music")
        XCTAssertEqual(count("opens", "Music"), 2, state)
        pull()
        waitFor("Browser")
        nothingNoticed(["Music", "Browser"])
    }

    func testAnAppIOSClosedWhileAwayIsBackOnScreen() {
        app.buttons["Lose Browser when away"].tap()
        openTwo()
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate()
        waitUntil("Browser is open again") { self.count("opens", "Browser") == 2 }
        waitFor("Browser")
        pull()
        waitFor("Music")
        XCTAssertEqual(count("opens", "Music"), 1, state)
    }

    func testOpenAppsAreThereAfterTandemItselfWasClosed() {
        openTwo()
        sleep(1)
        app.terminate()
        app.launchArguments = ["-keep"]
        app.launch()
        waitFor("Browser")
        pull()
        waitFor("Music")
    }

    func testTheStatusBarFollowsTheApp() {
        openTwo()
        waitUntil("dark over Browser") { self.state.hasSuffix("bar 3") }
        pull()
        waitFor("Music")
        waitUntil("light over Music") { self.state.hasSuffix("bar 1") }
        picture("light status bar")
        nothingNoticed(["Music", "Browser"])
    }

    func testTheSmallWindow() {
        openTwo()
        handle.tap()
        XCTAssertTrue(app.buttons["All apps"].waitForExistence(timeout: 3))
        usleep(700_000)
        // each card has one; only the middle card's is on the screen
        guard let button = app.buttons.matching(identifier: "Small window").allElementsBoundByIndex.first(where: { $0.isHittable }) else {
            return XCTFail("no button for the small window")
        }
        button.tap()
        waitFor("Music")
        // Browser is in the small window: a pull goes past it
        pull()
        waitFor("home")
        app.buttons["Open Browser"].tap()
        waitFor("Browser")
        XCTAssertEqual(count("opens", "Browser"), 1, state)
        pull()
        waitFor("Music")
        nothingNoticed(["Music", "Browser"])
    }

    func testPullsInARushEndClean() {
        openTwo()
        for _ in 0..<5 { pull(0.5, velocity: .fast) }
        // the switcher too, opened and left while it still moves
        for _ in 0..<2 {
            XCTAssertTrue(handle.waitForExistence(timeout: 3))
            handle.tap()
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        usleep(900_000)
        let shown = state.components(separatedBy: ":shown").count - 1
        XCTAssertEqual(shown, 1, state)
        nothingNoticed(["Music", "Browser"])
    }

    func testTheHandleComesBackWhenSomethingCoversIt() {
        app.buttons["Cover later"].tap()
        openTwo()
        usleep(4_000_000)
        pull()
        waitFor("Music")
    }

    func testTheHandleCanBeMoved() {
        openTwo()
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.8, thenDragTo: at(0.1, 0.35), withVelocity: .default, thenHoldForDuration: 0.1)
        usleep(600_000)
        XCTAssertLessThan(handle.frame.midX, app.frame.width / 2)
        waitFor("Browser")
        pull(toRight: true)
        waitFor("Music")
        nothingNoticed(["Music", "Browser"])
    }

    func testTurnedSideways() {
        openTwo()
        XCUIDevice.shared.orientation = .landscapeLeft
        waitFor("Browser")
        usleep(800_000)
        XCTAssertGreaterThan(app.frame.width, app.frame.height, "the screen did not turn")
        pull(0.6)
        waitFor("Music")
        picture("sideways")
        XCUIDevice.shared.orientation = .portrait
        usleep(800_000)
        waitFor("Music")
        XCTAssertEqual(count("touches", "Music"), 0)
        XCTAssertEqual(count("touches", "Browser"), 0)
    }
}
