// Drives the app each added website gets a copy of (WebsiteApp), over the small website in ci/harness/Site.
import XCTest

final class WebsiteTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication(bundleIdentifier: "io.github.seifonyx.tandem.site")
        // a message goes after 6 seconds, and a busy Mac can need longer than that to tap it
        app.launchEnvironment["TDWebsiteNotice"] = "30"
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
        if app.webViews.staticTexts[label].waitForExistence(timeout: 20) { return }
        picture("no \(label)")
        XCTFail("no \(label), only \(app.webViews.staticTexts.allElementsBoundByIndex.prefix(20).map(\.label))", file: file, line: line)
    }

    private func picture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func goBack(line: UInt = #line) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.0, dy: 0.6))
            .press(forDuration: 0.03, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.6)))
        waitFor("page one", line: line)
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

    /// What iOS does to a paused page on a phone: nothing of it is drawn any more.
    func testAPageThatIsGoneFromTheScreenComesBack() {
        app.launchEnvironment["TDWebsiteLosesPage"] = "1"
        open()
        waitFor("page one")
        let place = goDown()
        XCUIDevice.shared.press(.home)
        sleep(3)
        app.activate()
        let began = Date()
        waitFor("page one")
        XCTAssertLessThan(Date().timeIntervalSince(began), 12)
        XCTAssertEqual(text("loads "), "loads 1")
        XCTAssertEqual(Double(scrolled), Double(place), accuracy: 2)
        // and it can be used
        app.swipeDown()
        sleep(2)
        XCTAssertLessThan(scrolled, place)
        picture("website drawn again")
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
        goBack()
    }

    func testASwipeGoesBack() {
        open()
        waitFor("page one")
        app.webViews.links["Second page"].tap()
        waitFor("page two")
        waitFor("Row 5")
        goBack()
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

    private func player() {
        open("http://localhost:8765/watch.html?t=\(UUID().uuidString)")
        waitFor("watch page")
        waitFor("player ready")
    }

    /// The way an advertisement takes every tap: a clear sheet, and a listener that calls the tap off before the page has it.
    func testNoTapIsLostToAnAdvertisement() {
        for (count, trick) in ["Take taps", "Take by link"].enumerated() {
            player()
            app.webViews.buttons[trick].tap()
            sleep(1)
            // by place: the sheet lies over it for a finger too
            let spot = app.webViews.buttons["Anything"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            for time in 1...3 {
                spot.tap()
                waitFor("taps \(time)")
            }
            XCTAssertEqual(app.state, .runningForeground, trick)
            XCTAssertEqual(text("watch"), "watch page", trick)
            picture("website taps \(count + 1)")
            app.terminate()
        }
    }

    /// A page may call off a tap for a reason of its own, and that stays so.
    func testAPageMayStillStopATap() {
        player()
        app.webViews.buttons["Guarded"].tap()
        waitFor("guard holds")
    }

    /// Like a site with advertisements: the first tap wants a window. It gets none, and the tap still does what it was for.
    func testAWindowThePageOpensByItselfIsNeitherShownNorAskedAbout() {
        player()
        app.webViews.buttons["Anything"].tap()
        waitFor("windows 1")
        waitFor("taps 1")
        app.webViews.buttons["Anything"].tap()
        waitFor("taps 2")
        waitFor("windows 1")
        // a click no finger made, a clear sheet that is a link, and the page itself sent away
        for trick in ["Fake click", "Clear sheet", "Send away"] {
            app.webViews.buttons[trick].tap()
            // the sheet lies over everything now, and takes this tap
            if trick == "Clear sheet" { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap() }
            sleep(2)
            XCTAssertEqual(app.state, .runningForeground, trick)
            XCTAssertEqual(text("watch"), "watch page", trick)
            XCTAssertFalse(app.buttons["Open"].exists, trick)
        }
        picture("website without windows")
        // and it was never loaded again
        XCTAssertEqual(text("loads "), "loads 1")
    }

    func testAPlayerInAFramePlaysAndFillsTheScreen() {
        player()
        app.webViews.buttons["Play"].tap()
        waitFor("playing")
        picture("website plays")
        app.webViews.buttons["Full"].tap()
        waitFor("is full")
        // and stays so
        sleep(4)
        waitFor("is full")
        XCTAssertFalse(app.webViews.staticTexts["watch page"].isHittable)
        picture("website full screen")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        picture("website full screen on its side")
        // down to the edge: no black line where the home bar is
        waitFor("room \(Int(app.frame.width))x\(Int(app.frame.height))")
        waitFor("is full")
        app.webViews.buttons["Full"].tap()
        waitFor("not full")
        waitFor("watch page")
        // the page has its place back, on its side and upright
        sleep(2)
        picture("website after full screen on its side")
        XCTAssertEqual(app.webViews.firstMatch.frame.width, app.frame.width, accuracy: 1)
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        picture("website after full screen")
        XCTAssertEqual(app.webViews.firstMatch.frame.width, app.frame.width, accuracy: 1)
        waitFor("watch page")
        waitFor("still playing")
    }

    /// What Tandem leaves in a website's app: a copy of a folder with extensions, and which of them are on.
    @discardableResult
    private func give(_ folder: String, ads: Bool, _ items: [(id: String, name: String)]) throws -> URL {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let from = project.appendingPathComponent(folder), to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try XCTSkipUnless(FileManager.default.fileExists(atPath: from.appendingPathComponent("ads.json").path), "not downloaded")
        try FileManager.default.copyItem(at: from, to: to)
        try choose(ads: ads, items, in: to)
        app.launchEnvironment["TDWebsiteExtensions"] = to.path
        // the real list blocks a page that is called ads.html
        open("http://localhost:8765/reading.html?t=\(UUID().uuidString)")
        waitFor("ads page")
        return to
    }

    private func choose(ads: Bool, _ items: [(id: String, name: String)], in folder: URL) throws {
        var set: [String: Any] = ["items": items.map { ["id": $0.id, "name": $0.name, "version": "1"] }]
        if ads { set["ads"] = "1" }
        try JSONSerialization.data(withJSONObject: set).write(to: folder.appendingPathComponent("set.json"), options: .atomic)
    }

    private func pullDown() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
    }

    /// Pulls the page down and picks from what comes up.
    private func pick(_ name: String, line: UInt = #line) {
        options(line: line)
        let button = app.buttons[name].firstMatch
        if !button.waitForExistence(timeout: 5) {
            picture("no \(name)")
            XCTFail("no \(name), only \(app.buttons.allElementsBoundByIndex.map(\.label))", line: line)
        }
        button.tap()
    }

    private func options(line: UInt = #line) {
        pullDown()
        XCTAssertTrue(app.buttons["Options"].waitForExistence(timeout: 5), "no options", line: line)
        app.buttons["Options"].tap()
    }

    /// How often the test extension was spoken to, as it told this page.
    private func hello(line: UInt = #line) -> Int {
        let answer = app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'hello '")).firstMatch
        if !answer.waitForExistence(timeout: 30) {
            picture("no hello")
            XCTFail("the extension didn't answer", line: line)
        }
        return Int(answer.label.dropFirst(6)) ?? 0
    }

    func testAdsStayOutAndAnExtensionWorks() throws {
        try give("ci/harness/Site/extensions", ads: true, [("test extension", "Test extension")])
        waitFor("banner blocked")
        XCTAssertFalse(app.webViews.staticTexts["Buy this"].exists)
        XCTAssertFalse(app.webViews.staticTexts["Buy those"].exists)
        // its background part answered the page, and kept a number. The very first start can be slower than the page, which is
        // then loaded again by itself
        let first = hello()
        picture("website with the ad blocker")
        pick("Test extension")
        waitFor("popup sees Ads page")
        picture("website extension popup")
        app.terminate()
        app.launch()
        waitFor("ads page")
        // it goes on from the number it kept
        XCTAssertGreaterThan(hello(), first)
        pick("Load without the ad blocker")
        waitFor("banner came")
        waitFor("Buy this")
    }

    /// Turned on and off in Tandem while the website is open behind it.
    func testWhatIsTurnedOnReachesAnOpenWebsite() throws {
        let folder = try give("ci/harness/Site/extensions", ads: false, [])
        waitFor("banner came")
        waitFor("Buy this")
        try choose(ads: true, [("test extension", "Test extension")], in: folder)
        waitFor("banner blocked")
        _ = hello()
        XCTAssertFalse(app.webViews.staticTexts["Buy this"].exists)
        picture("website with what was turned on")
        // loaded again once, not over and over: every load counts one more
        sleep(3)
        let said = hello()
        sleep(6)
        XCTAssertEqual(hello(), said)
        try choose(ads: false, [], in: folder)
        waitFor("banner came")
        waitFor("Buy this")
        XCTAssertEqual(app.webViews.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'hello'")).count, 0)
    }

    /// The real list takes a while the first time; on a phone Tandem has done that before.
    private func openWithTheListReady() {
        sleep(20)
        app.terminate()
        app.launch()
        waitFor("ads page")
        sleep(2)
    }

    func testTheRealListHidesAds() throws {
        try give("build/extensions", ads: true, [])
        openWithTheListReady()
        picture("website with the real list")
        XCTAssertFalse(app.webViews.staticTexts["Buy that"].exists)
    }

    func testTheSuggestedExtensionsWork() throws {
        try give("build/extensions", ads: true, [("github:darkreader/darkreader", "Dark Reader"), ("github:uBlockOrigin/uBOL-home", "uBlock Origin Lite")])
        waitFor("dark yes")
        openWithTheListReady()
        waitFor("dark yes")
        XCTAssertFalse(app.webViews.staticTexts["Buy that"].exists)
        picture("website made dark")
        pick("uBlock Origin Lite")
        sleep(4)
        picture("website with uBlock Origin Lite")
    }

    /// A file the phone can't show, and one the page made itself.
    func testAFileIsDownloadedAndCanBeSaved() {
        open("http://localhost:8765/files.html?t=\(UUID().uuidString)")
        for (link, file) in [("Get notes", "notes.bin"), ("Get made", "made here.txt")] {
            waitFor("files page")
            app.webViews.links[link].tap()
            if !app.staticTexts["\(file) is ready"].waitForExistence(timeout: 20) {
                picture("no \(file)")
                XCTFail("no \(file), only \(app.staticTexts.allElementsBoundByIndex.prefix(20).map(\.label))")
            }
        }
        picture("website download")
        app.buttons["Save"].firstMatch.tap()
        sleep(4)
        picture("website download being saved")
    }

    func testFindingAWordAndTheSizeOfTheText() {
        open("http://localhost:8765/reading.html?t=\(UUID().uuidString)")
        waitFor("ads page")
        let before = app.webViews.staticTexts["ads page"].frame.height
        pick("Text size")
        app.buttons["Larger"].tap()
        app.buttons["Larger"].tap()
        XCTAssertTrue(app.buttons["130%"].waitForExistence(timeout: 5))
        picture("website text size")
        app.buttons["Done"].tap()
        let larger = app.webViews.staticTexts["ads page"].frame.height
        XCTAssertGreaterThan(larger, before * 1.15)
        app.terminate()
        app.launch()
        waitFor("ads page")
        XCTAssertEqual(app.webViews.staticTexts["ads page"].frame.height, larger, accuracy: 1, "it isn't kept")
        pick("Find on this page")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8) || app.textFields.firstMatch.exists, "nowhere to type what to find")
        app.typeText("Buy")
        sleep(2)
        picture("website find on page")
    }

    func testASiteThatCannotBeReachedSaysSo() {
        open("http://localhost:8799/index.html")
        XCTAssertTrue(app.buttons["Try again"].waitForExistence(timeout: 20))
        picture("website not reached")
    }
}
