// What stands above the apps, in LiveContainer's own grid: it has its place, its buttons work, and nothing is left of it when it is gone.
import XCTest

final class AppListTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["-apps"]
        app.launch()
        XCTAssertTrue(icon("More").waitForExistence(timeout: 10))
    }

    override func tearDown() { XCUIDevice.shared.orientation = .portrait }

    private func icon(_ name: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch }

    /// Where the apps begin. They may be gone for a moment while they are drawn anew, but not longer.
    private var top: CGFloat {
        let from = Date()
        while true {
            if let more = try? icon("More").snapshot() {
                let gone = Date().timeIntervalSince(from)
                if gone > 1 { print("apps: looked for More for \(String(format: "%.1f", gone)) s") }
                return more.frame.minY
            }
            if Date().timeIntervalSince(from) > 4 { break }
            usleep(50_000)
        }
        picture("apps without More")
        let seen = app.staticTexts.allElementsBoundByIndex.prefix(14).map { "\($0.label.prefix(14)) \(Int($0.frame.minY))" }
        XCTFail("the apps are gone; there is: \(seen.joined(separator: ", "))")
        return .nan
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Everything above the apps ends before they begin, and not far before.
    private func fits(_ rows: Int, line: UInt = #line) {
        let last = app.buttons["Fail"]
        XCTAssertTrue(app.staticTexts["Row \(rows)"].waitForExistence(timeout: 3), "no row \(rows)", line: line)
        XCTAssertFalse(app.staticTexts["Row \(rows + 1)"].exists, line: line)
        let end = Date(timeIntervalSinceNow: 3)
        // under the title bar, not behind it or above the screen
        let title = app.staticTexts["Updates"], bar = app.navigationBars.firstMatch
        while Date() < end, !(0..<60).contains(top - last.frame.maxY) || title.frame.minY < bar.frame.maxY - 1 { usleep(100_000) }
        XCTAssertTrue((0..<60).contains(top - last.frame.maxY), "the apps begin at \(top), what is above ends at \(last.frame.maxY)", line: line)
        XCTAssertGreaterThanOrEqual(title.frame.minY, bar.frame.maxY - 1, line: line)
    }

    private func again(_ way: String) {
        app.terminate()
        app.launchArguments = ["-apps", "-way", way]
        app.launch()
        XCTAssertTrue(icon("More").waitForExistence(timeout: 10))
        testItGrowsAndGoes()
    }
    func testWay1() { again("1") }
    func testWay2() { again("2") }
    func testWay3() { again("3") }

    func testItGrowsAndGoes() {
        fits(1)
        picture("apps 1 row")
        icon("More").tap()
        fits(2)
        icon("More").tap()
        fits(3)
        picture("apps 3 rows")
        let full = top
        icon("None").tap()
        XCTAssertTrue(app.staticTexts["Row 1"].waitForNonExistence(timeout: 3))
        let end = Date(timeIntervalSinceNow: 3)
        while Date() < end, top > full - 150 { usleep(100_000) }
        XCTAssertLessThan(top, full - 150, "its place is still there")
        picture("apps nothing above")
        icon("More").tap()
        fits(1)
    }

    /// What appears above while someone is down among the apps doesn't move them.
    func testSomeoneAmongTheAppsIsNotMoved() {
        fits(1)
        app.swipeUp()
        let some = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'App '")).allElementsBoundByIndex.first { $0.isHittable && $0.frame.minY > 250 }
        guard let some else { return XCTFail("no app in sight") }
        let name = some.label, before = some.frame.minY
        // a tap on an app makes the text above longer by a line or more
        for _ in 0..<12 { icon(name).tap() }
        sleep(1)
        XCTAssertEqual(icon(name).frame.minY, before, accuracy: 4)
    }

    func testItsButtonsWork() {
        icon("More").tap()
        fits(2)
        app.buttons["Update 2"].tap()
        XCTAssertTrue(app.staticTexts["pressed 2"].waitForExistence(timeout: 3))
        app.buttons["Sheet"].tap()
        XCTAssertTrue(app.buttons["Close the sheet"].waitForExistence(timeout: 5))
        app.buttons["Close the sheet"].tap()
        XCTAssertTrue(app.buttons["Close the sheet"].waitForNonExistence(timeout: 3))
        app.buttons["Fail"].tap()
        app.alerts.buttons["OK"].tap()
        icon("App 3").tap()
        XCTAssertTrue(app.staticTexts["pressed 2 App 3"].waitForExistence(timeout: 3))
    }

    func testItComesThroughTurningScrollingAndOtherPages() {
        icon("More").tap()
        fits(2)
        app.swipeUp()
        app.swipeUp()
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        fits(2)
        icon("Page").tap()
        XCTAssertTrue(app.staticTexts["A page"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.firstMatch.tap()
        fits(2)
        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Another page"].waitForExistence(timeout: 3))
        app.tabBars.buttons["Apps"].tap()
        fits(2)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        picture("apps sideways")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        fits(2)
        app.buttons["Update 1"].tap()
        XCTAssertTrue(app.staticTexts["pressed 1"].waitForExistence(timeout: 3))
        picture("apps after turning")
    }

    private func choose(_ what: String) {
        app.buttons["lc.appList.layout"].firstMatch.tap()
        XCTAssertTrue(app.buttons[what].waitForExistence(timeout: 3), what)
        app.buttons[what].tap()
    }

    func testAsAList() {
        choose("lc.appList.layout.list")
        let run = app.buttons["lc.appBanner.run"].firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 3))
        fits(1)
        run.tap()
        fits(2)
        app.buttons["Update 2"].tap()
        XCTAssertTrue(app.staticTexts["pressed 2"].waitForExistence(timeout: 3))
        picture("apps as a list")
        choose("lc.appList.layout.grid")
        XCTAssertTrue(run.waitForNonExistence(timeout: 3))
        fits(2)
    }

    func testMovingTheApps() {
        choose("lc.appList.editLayout")
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 3))
        picture("apps can be moved")
        app.buttons["Done"].tap()
        fits(1)
        icon("App 1").press(forDuration: 1)
        XCTAssertTrue(app.buttons["Run"].waitForExistence(timeout: 3))
    }
}
