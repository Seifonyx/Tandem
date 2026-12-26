// What widgets look like, and what the helper in every open app writes down for them.
import XCTest

final class WidgetTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testTheFaces() {
        app.launchArguments = ["-widgets"]
        app.launch()
        XCTAssertTrue(app.staticTexts["pressed nothing"].waitForExistence(timeout: 10))
        for text in ["A Rather Long Song Title", "Dinner at 7", "Ask Player"] { XCTAssertTrue(app.staticTexts[text].firstMatch.exists, "no \(text)") }
        picture("widgets 1")
        app.buttons["Next"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["pressed Next"].waitForExistence(timeout: 3))
        app.swipeUp()
        app.buttons["Own button"].firstMatch.tap()
        picture("widgets 2")
        app.swipeUp()
        app.swipeUp()
        XCTAssertTrue(app.descendants(matching: .any)["App 6"].firstMatch.exists)
        picture("widgets 3")
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        XCTAssertTrue(app.staticTexts["pressed Own button"].waitForExistence(timeout: 3))
    }

    func testWhatAnAppSays() {
        app.launchArguments = ["-feed"]
        app.launch()
        func waitFor(_ text: String, line: UInt = #line) {
            let label = app.staticTexts.matching(NSPredicate(format: "identifier == 'feed' AND label CONTAINS %@", text)).firstMatch
            XCTAssertTrue(label.waitForExistence(timeout: 12), "no \(text) in: \(app.staticTexts["feed"].label.replacingOccurrences(of: "\n", with: " / "))", line: line)
        }
        waitFor("song Song, Artist, Album, 100, plays")
        waitFor("cover 320")
        waitFor("shortcuts Search")
        waitFor("alert Hello, There, badge 4")
        waitFor("piece yes")
        // an app that closed at once starts without the helper the next time, and the mark goes when it stays open
        waitFor("starts yes,no,yes, mark false")
        app.buttons["Press next"].tap()
        waitFor("pressed next")
        app.buttons["Press pause"].tap()
        waitFor("pressed next,pause")
        waitFor("stands")
        app.buttons["Use shortcut"].tap()
        waitFor("pressed next,pause search")
        // locked: nothing may be written any more
        app.buttons["Lock it"].tap()
        waitFor("folder gone")
        sleep(5)
        waitFor("folder gone")
    }
}
