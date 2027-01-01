// The rules of full screen switching (Stage/StageLogic.swift) and of updates (Updates/UpdateRules.swift), checked on the
// Mac without a phone. Built and run by ci/ci.sh.
import CoreGraphics
import Foundation

var checks = 0
var wrong: [String] = []
func check(_ what: String, _ ok: Bool) {
    checks += 1
    if !ok { wrong.append(what) }
}

// which app a pull leads to
var order = StageOrder()
check("nothing open: a pull leads nowhere", order.pullTarget == nil)
order.open("music")
check("one app open: a pull goes home", order.pullTarget == .home)
order.go(to: .home)
check("from home a pull goes back to it", order.pullTarget == .app("music"))
order.open("browser")
check("two open: a pull goes to the one before", order.pullTarget == .app("music"))
order.go(to: .app("music"))
check("and the next pull comes back", order.pullTarget == .app("browser") && order.current == "music")
order.open("notes")
check("the most recent come first", order.recents == ["notes", "music", "browser"])
order.goHome()
check("home closes nothing", order.recents.count == 3 && order.place == .home)
order.go(to: .app("gone"))
check("an app that isn't open can't be gone to", order.current == nil && order.recents.count == 3)
order.open("music")
order.close("notes")
check("closing another app leaves this one on screen", order.current == "music" && order.recents == ["music", "browser"])
order.close("music")
check("closing the app on screen shows home, not another app", order.current == nil && order.recents == ["browser"])
order.close("browser")
check("all closed: a pull leads nowhere", order.pullTarget == nil && order.place == .home)

// when letting go switches
let width: CGFloat = 390
check("a touch that didn't move doesn't switch", !StagePull.switches(distance: 0, velocity: 2000, width: width))
check("a short slow pull doesn't switch", !StagePull.switches(distance: 80, velocity: 0, width: width))
check("a pull past a third switches", StagePull.switches(distance: 150, velocity: 0, width: width))
check("a flick switches", StagePull.switches(distance: 40, velocity: 900, width: width))
check("pushing back cancels, however far it was", !StagePull.switches(distance: 300, velocity: -400, width: width))
check("no width, no switch", !StagePull.switches(distance: 300, velocity: 0, width: 0))
check("progress stays between 0 and 1", StagePull.progress(distance: -20, width: width) == 0 && StagePull.progress(distance: 900, width: width) == 1)

// the small window
var three = StageOrder()
["a", "b", "c"].forEach { three.open($0) }
three.float("c")
check("an app in the small window makes way for the one before it", three.current == "b" && three.floating == "c")
check("a pull goes past the small window", three.pullTarget == .app("a") && three.reachable == ["b", "a"])
three.open("c")
check("back from the small window it is on screen", three.current == "c" && three.floating == nil)
three.float("c"); three.land()
check("closing the small window keeps the app open", three.current == "b" && three.reachable == ["b", "c", "a"])
three.float("b"); three.close("b")
check("an app that ends takes its small window along", three.floating == nil && !three.recents.contains("b"))
var single = StageOrder()
single.open("a"); single.float("a")
check("the only app in the small window: home, and nowhere to pull to", single.place == .home && single.pullTarget == nil)

// apps that iOS closed
var kept = StageOrder()
kept.open("a"); kept.remember("b"); kept.remember("a")
check("an app from last time goes behind the open ones", kept.recents == ["a", "b"] && kept.current == "a")
func ended(onScreen: Bool, away: Bool, can: Bool = true, reopened: TimeInterval? = nil) -> StageEnd {
    StageEnd.of(onScreen: onScreen, whileAway: away, canReopen: can, reopenedFor: reopened)
}
check("closed while away: it comes back", ended(onScreen: true, away: true) == .asleep && ended(onScreen: false, away: true) == .asleep)
check("closed behind another app: it keeps its card", ended(onScreen: false, away: false) == .asleep)
check("ended in use: it goes", ended(onScreen: true, away: false) == .gone)
check("a locked app never comes back by itself", ended(onScreen: true, away: true, can: false) == .gone)
check("opened again and ended at once: not a third time", ended(onScreen: true, away: true, reopened: 4) == .gone
    && ended(onScreen: true, away: true, reopened: 400) == .asleep)
let noon = Date(timeIntervalSince1970: 1_800_000_000)
check("ended while away", StageEnd.wasAway(isAway: true, returned: nil, lastAlive: nil, now: noon))
check("heard of a moment after the return", StageEnd.wasAway(isAway: false, returned: noon - 1, lastAlive: nil, now: noon))
check("last alive before the return", StageEnd.wasAway(isAway: false, returned: noon - 60, lastAlive: noon - 900, now: noon))
check("ended long after the return", !StageEnd.wasAway(isAway: false, returned: noon - 60, lastAlive: noon - 2, now: noon)
    && !StageEnd.wasAway(isAway: false, returned: nil, lastAlive: noon - 2, now: noon))

// an app that starts, and one that starts again
check("its card goes when the app is there, not before it fills the screen",
      StageStart.isOver(waited: 0.4, hasDrawn: true) && !StageStart.isOver(waited: 0.1, hasDrawn: true))
check("a slow app keeps its card, but not for good",
      !StageStart.isOver(waited: 4, hasDrawn: false) && StageStart.isOver(waited: 6, hasDrawn: false))
check("so does one that says nothing", !StageStart.isOver(waited: 2, hasDrawn: nil) && StageStart.isOver(waited: 3, hasDrawn: nil))
check("one that ended long ago opens at once", StageStart.wait(ended: noon - 60, lastAlive: noon - 61, now: noon) == 0)
check("one that just ended waits the rest of half a second", abs(StageStart.wait(ended: noon - 0.2, lastAlive: nil, now: noon) - 0.3) < 0.001)
check("after Tandem ended: at once, unless it was there a moment ago",
      StageStart.wait(ended: nil, lastAlive: noon - 30, now: noon) == 0 && StageStart.wait(ended: nil, lastAlive: noon - 1, now: noon) == 0.5
          && StageStart.wait(ended: nil, lastAlive: nil, now: noon) == 0.5)

// the clock and battery
check("light and dark as the app asks", StageBar(1).isLight == true && StageBar(3).isLight == false && !StageBar(1).isHidden)
check("hidden only when it surely asks for it", StageBar(3 + 16).isHidden && !StageBar(16).isHidden && StageBar(0) == StageBar(16))

// the cards of the switcher
let cards = StageCards(size: CGSize(width: 390, height: 844), count: 3)
check("the first card rests in the middle", cards.offset(of: 0, scroll: 0) == 0)
check("cards don't overlap", cards.step > cards.size.width * cards.scale)
check("the next card shows at the edge", cards.offset(of: 1, scroll: 0) - cards.size.width * cards.scale / 2 < cards.size.width / 2)
check("a tap in the middle is the first card", cards.card(at: 0, scroll: 0) == 0)
check("a tap at the right edge is the second", cards.card(at: 185, scroll: 0) == 1)
check("a tap at the left edge is no card", cards.card(at: -185, scroll: 0) == nil)
check("scrolled along, the left edge is the first card", cards.card(at: -185, scroll: 1) == 0)
check("a drag to the left moves on", cards.scroll(from: 0, translation: -cards.step) == 1)
check("past the first card it resists", cards.scroll(from: 0, translation: cards.step) == -0.3)
check("past the last card it resists", abs(cards.scroll(from: 2, translation: -cards.step) - 2.3) < 0.001)
check("it comes to rest on a card", cards.resting(scroll: 0.6, velocity: 0) == 1 && cards.resting(scroll: 0.4, velocity: 0) == 0)
check("a flick goes one further", cards.resting(scroll: 0.2, velocity: -1200) == 1)
check("never past the ends", cards.resting(scroll: 2, velocity: -9000) == 2 && cards.resting(scroll: 0, velocity: 9000) == 0)
check("no cards: rests at 0", StageCards(size: cards.size, count: 0).resting(scroll: 0, velocity: -500) == 0)

// the handle
let screen = CGSize(width: 390, height: 844)
check("it starts on the right", StageHandlePosition().center(in: screen, handleWidth: 24) == CGPoint(x: 378, y: 0.6 * 844))
check("dropped on the left half it goes left", !StageHandlePosition.at(CGPoint(x: 100, y: 400), in: screen).onRight)
check("it stays clear of the corners", StageHandlePosition.at(CGPoint(x: 300, y: 5), in: screen).fraction == 0.15
    && StageHandlePosition.at(CGPoint(x: 300, y: 840), in: screen).fraction == 0.85)
check("turned sideways it stays on the screen", StageHandlePosition(onRight: true, fraction: 0.85).center(in: CGSize(width: 844, height: 390), handleWidth: 24).y < 390)

// updates: which app gets which
let link = URL(string: "https://example.com/a.ipa")!
func entry(_ version: String, source: String = "s1", name: String = "Player", id: String = "com.player") -> UpdateEntry {
    UpdateEntry(source: source, sourceName: source, name: name, bundleID: id, version: version, url: link)
}
let origin = UpdateOrigin(source: "s1", name: "Player", version: "1.2")
func find(_ origin: UpdateOrigin?, _ entries: [UpdateEntry], version: String = "1.2") -> FoundUpdate? {
    UpdateRules.find(bundleID: "com.player", version: version, origin: origin, in: entries)
}
check("1.10 is newer than 1.9", UpdateRules.isNewer("1.10", than: "1.9"))
check("1.0 and 1.0.0 are the same", !UpdateRules.isNewer("1.0.0", than: "1.0") && !UpdateRules.isNewer("1.0", than: "1.0.0"))
check("v2 and 2.0 are the same", !UpdateRules.isNewer("v2", than: "2.0") && !UpdateRules.isNewer("2.0", than: "v2"))
check("a beta comes before its release", UpdateRules.isNewer("1.0", than: "1.0-beta") && !UpdateRules.isNewer("1.0-beta", than: "1.0"))
check("beta 10 comes after beta 9", UpdateRules.isNewer("1.0-beta10", than: "1.0-beta9"))
check("older is not newer", !UpdateRules.isNewer("1.9.9", than: "2"))
check("a newer version in its own source installs by itself", find(origin, [entry("1.3")])?.isAutomatic == true)
check("the same version does nothing", find(origin, [entry("1.2")]) == nil)
check("the source's version counts, not the one inside the app", find(origin, [entry("1.2")], version: "0.9") == nil)
check("another source's build never replaces it", find(origin, [entry("9.0", source: "s2")]) == nil)
check("another build in the same source never replaces it", find(origin, [entry("9.0", name: "Player Mod")]) == nil)
check("two entries that look the same: hands off", find(origin, [entry("1.3"), entry("1.4")]) == nil)
check("an app from a file is offered, not installed", find(nil, [entry("1.3")])?.isAutomatic == false)
check("an app from a file with two candidates is left alone", find(nil, [entry("1.3"), entry("1.4", source: "s2")]) == nil)
check("a different app is never a match", find(nil, [entry("9.0", id: "com.other")]) == nil)
check("the origin survives being stored", UpdateOrigin(origin.stored) == origin && UpdateOrigin(["source": "s1"]) == nil)

// updates: Tandem itself
let tandem = entry("4.0.1", name: "Tandem", id: "com.kdt.livecontainer")
let sourceRead = SourceList(Data(#"""
{"name": "A source", "apps": [
 {"name": "One", "bundleIdentifier": "a.one", "versions": [{"version": "3", "downloadURL": "https://x.y/3.ipa"}, {"version": "2", "downloadURL": "https://x.y/2.ipa"}]},
 {"name": "Two", "bundleIdentifier": "a.two", "version": "1.5", "downloadURL": "two.ipa"},
 {"name": "Three", "bundleIdentifier": "a.three", "versions": [{"version": "9"}, {"version": "8", "downloadURL": "https://x.y/8.ipa"}], "size": "odd"},
 {"name": 4, "bundleIdentifier": "a.four"}, {"name": "Five", "bundleIdentifier": "a.five"}]}
"""#.utf8), from: web("https://x.y/list/apps.json"))
check("a source is read, the newest version of each app", sourceRead?.apps.map(\.version) == ["3", "1.5", "8"] && sourceRead?.name == "A source")
check("a link in it may be short", sourceRead?.apps[1].url == web("https://x.y/list/two.ipa"))
check("a page that is no source isn't one", SourceList(Data("<html>".utf8), from: web("https://x.y")) == nil && SourceList(Data("{}".utf8), from: web("https://x.y")) == nil)
if let own = try? Data(contentsOf: URL(fileURLWithPath: "altstore.json")), let list = SourceList(own, from: web("https://x.y/altstore.json")) {
    check("Tandem is found in its own source", UpdateRules.own("4.0.0", in: list.apps) != nil)
}
check("a newer Tandem is noticed", UpdateRules.own("4.0.0", in: [entry("9.0"), tandem]) == tandem)
check("this Tandem is not", UpdateRules.own("4.0.1", in: [tandem]) == nil && UpdateRules.own("4.1", in: [tandem]) == nil)
check("another app never counts as Tandem", UpdateRules.own("4.0.0", in: [entry("9.0")]) == nil)
let ipa = URL(string: "https://example.com/v4.0.1/Tandem.ipa?a=1&b=2")!
let store = UpdateRules.storeLink(ipa, format: "altstore://install?url=%@")
check("the store gets the whole address", store?.scheme == "altstore" && store?.host == "install"
    && store.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } == [URLQueryItem(name: "url", value: ipa.absoluteString)])
check("what was updated, in one line", UpdateRules.list([.init(name: "Lumen", version: "0.13"), .init(name: "Player", version: "2")]) == "Lumen 0.13, Player 2")

// updates: the installed copy is never lost
let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-\(UUID().uuidString)")
let installed = folder.appendingPathComponent("com.player.app")
func write(_ text: String) {
    try? FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
    try? Data(text.utf8).write(to: installed.appendingPathComponent("version"))
}
func read() -> String? { try? String(contentsOf: installed.appendingPathComponent("version"), encoding: .utf8) }
write("old")
if let old = try? UpdateFiles.setAside(installed) {
    check("set aside, its place is free", read() == nil)
    write("new")
    try? UpdateFiles.putBack(old)
    check("a failed update puts the old version back", read() == "old")
} else { check("an app can be set aside", false) }
_ = try? UpdateFiles.setAside(installed)
write("half")
check("closed in the middle: the next start puts it back", UpdateFiles.recover(in: folder) == ["com.player.app"] && read() == "old")
check("and only once", UpdateFiles.recover(in: folder).isEmpty && read() == "old")
try? FileManager.default.removeItem(at: folder)

// updates from GitHub
check("any link into a project", ["https://github.com/Seifonyx/TagLens", "github.com/Seifonyx/TagLens/releases/tag/build-16", "https://github.com/Seifonyx/TagLens.git"]
    .allSatisfy { GitHubReleases.project($0) == "Seifonyx/TagLens" })
check("not a project", GitHubReleases.project("https://github.com/Seifonyx") == nil && GitHubReleases.project("https://github.com.evil.com/a/b") == nil)
check("the version in a release's name", GitHubReleases.version(of: "native-ios-v0.12.1") == "0.12.1" && GitHubReleases.version(of: "build-16") == "16"
    && GitHubReleases.version(of: "ios-latest") == nil)
let download = UpdateOrigin(download: web("https://github.com/a/b/releases/download/v1.2/App.ipa"))
check("downloaded from GitHub, it updates from there", download?.project == "a/b" && download?.version == "1.2")
check("downloaded from elsewhere it doesn't", UpdateOrigin(download: web("https://example.com/a/b/releases/download/v1.2/App.ipa")) == nil)
let gitHub = GitHubReleases.read(Data(#"""
[{"tag_name":"v0.9","assets":[{"name":"p.dylib","browser_download_url":"https://g/9"}]},
 {"tag_name":"v0.10.1","prerelease":true,"assets":[{"name":"p.dylib","browser_download_url":"https://g/101"},{"name":"x.dylib","browser_download_url":"https://g/x"}]},
 {"tag_name":"v0.10","assets":[{"name":"p.dylib","browser_download_url":"https://g/10"}]},
 {"tag_name":"v3","draft":true,"assets":[{"name":"p.dylib","browser_download_url":"https://g/3"}]},
 {"tag_name":"v2","assets":[{"name":"notes.txt","browser_download_url":"https://g/2"}]}]
"""#.utf8)) ?? []
func newest(_ test: Bool, _ libraries: Set<String>) -> GitHubReleases.Content? {
    GitHubReleases.newest(gitHub, testBuilds: test, app: "Player", libraries: libraries)?.content
}
check("the newest that has the app's files, no drafts", newest(false, ["p.dylib"]) == .files(["p.dylib": web("https://g/10")]))
check("test versions only when asked for, and only its own files", newest(true, ["p.dylib", "other.dylib"]) == .files(["p.dylib": web("https://g/101")]))
check("nothing for an app without such files", newest(true, []) == nil)
func whole(_ names: String...) -> GitHubReleases.Content? {
    GitHubReleases.content(of: .init(version: "1", isTest: false, files: names.map { .init(name: $0, url: web("https://g/\($0)")) }), app: "Player", libraries: ["p.dylib"])
}
check("a whole app goes before files", whole("p.dylib", "Any.ipa") == .app(web("https://g/Any.ipa")))
check("of several apps only the one with its name", whole("Player.ipa", "Player-lite.ipa") == .app(web("https://g/Player.ipa")) && whole("A.ipa", "B.ipa") == nil)
let linked = UpdateOrigin(project: "a/b", testBuilds: true)
check("a link is stored whole", UpdateOrigin(linked.stored) == linked)
let fresh = UpdateEntry(source: linked.source, sourceName: "GitHub", name: linked.name, bundleID: "x.y", version: "16", url: web("https://g/1"))
check("an unknown version: the newest is offered, never put in unasked", UpdateRules.find(bundleID: "x.y", version: "1.1.16", origin: linked, in: [fresh])?.isAutomatic == false)
let known = UpdateOrigin(project: "a/b", version: "15")
check("a known one updates by itself", UpdateRules.find(bundleID: "x.y", version: "1.1.15", origin: known, in: [fresh])?.isAutomatic == true)
func library(_ version: String) -> [Data] { [Data("code\0\(version)\0more".utf8)] }
check("a file tells its version, as a whole word", GitHubReleases.installed(gitHub, versions: [], libraries: library("0.10.1"))?.isTest == true
    && GitHubReleases.installed(gitHub, versions: [], libraries: library("0.10"))?.version == "0.10"
    && GitHubReleases.installed(gitHub, versions: [], libraries: library("0.10.2")) == nil)
check("an app tells it by its build number", GitHubReleases.installed([.init(version: "16", isTest: false, files: [])], versions: ["1.1.16", "16"], libraries: [])?.version == "16")
let after = UpdateOrigin(fresh, after: linked)
check("and then it is up to date, with the same choice", UpdateRules.find(bundleID: "x.y", version: "1.1.16", origin: after, in: [fresh]) == nil && after.testBuilds)
check("an error page is no library", !GitHubReleases.isLibrary(Data(repeating: 60, count: 40_000)) && GitHubReleases.isLibrary(Data([0xcf, 0xfa, 0xed, 0xfe]) + Data(count: 40_000)))

// widgets
let player = WidgetApp(id: "Player.app", name: "Player", bundleID: "x.player", container: "one", version: "1")
let clock = Date(timeIntervalSince1970: 1_800_000_000), second = clock.timeIntervalSince1970
func says(playing: Bool? = nil, age: Double = 5, alertAge: Double? = nil, badge: Int? = nil) -> WidgetFeed {
    WidgetFeed(time: second - age, song: playing.map { .init(title: "Song", artist: "Artist", duration: 100, elapsed: 20, at: second - 10, isPlaying: $0) },
               cover: playing == nil ? nil : "c", shortcuts: [.init(type: "s", title: "Search")], badge: badge,
               alert: alertAge.map { .init(title: "Hello", body: "There", at: second - $0) })
}
func face(_ feed: WidgetFeed?, _ content: WidgetContent = .automatic, card: WidgetCard? = nil, hasPiece: Bool = false) -> WidgetFace {
    WidgetRules.face(player, feed, card: card, content: content, hasPiece: hasPiece, now: clock)
}
let playing = face(says(playing: true, alertAge: 60), hasPiece: true)
check("what plays goes first", playing.title == "Song" && playing.text == "Artist" && playing.picture == .cover)
check("its buttons work where it is", playing.controls.map(\.action) == [.tell("previous"), .tell("toggle"), .tell("next")] && playing.controls.allSatisfy(\.staysHere))
check("how far it is goes on from when the app said it", playing.progress == clock.addingTimeInterval(-30)...clock.addingTimeInterval(70))
check("an app that iOS closed doesn't go on playing", face(says(playing: true, age: 600)).progress == nil)
check("play opens an app that stands still", face(says(playing: false)).controls.map(\.action) == [.tell("play")] && !face(says(playing: false)).controls[0].staysHere)
check("then the chosen part of its screen", face(says(playing: false, alertAge: 60), hasPiece: true).picture == .piece)
check("then what is new", face(says(playing: false, alertAge: 60)).title == "Hello" && face(says(alertAge: 13 * 3600)).title == "Player")
check("an alert to come isn't told early", face(says(alertAge: -600)).title == "Player")
check("else its shortcuts, and its name", face(says(badge: 2)).buttons.map(\.action) == [.tell("shortcut:s")] && face(says(badge: 2)).badge == 2 && face(nil).title == "Player")
check("what was chosen, whatever else there is", face(says(playing: true), .shortcuts).title == "Player" && face(nil, .song).text == "Nothing playing")
let ownCard = WidgetCard(title: "{song|Quiet}", text: "by {artist}", color: "#102030", cover: true, buttons: [.init(title: "New", action: "url:x://new")], tap: "shortcut:s")
let ownFace = face(says(playing: true), card: ownCard)
check("an app's own card comes first", ownFace.title == "Song" && ownFace.text == "by Artist" && ownFace.color == "#102030" && ownFace.picture == .cover)
check("its buttons and its tap", ownFace.buttons.map(\.action) == [.url("x://new")] && ownFace.tap == .tell("shortcut:s"))
check("a text without its value goes", face(nil, card: ownCard).title == "Quiet" && face(nil, card: ownCard).text == nil)
check("a card with nothing to say leaves it to the automatic one", face(says(badge: 1), card: WidgetCard(title: "{song}")).title == "Player")
check("but the person's own choice goes before it", face(says(alertAge: 5), .alerts, card: ownCard).title == "Hello")
check("a card can be one line", (try? JSONDecoder().decode(WidgetCard.self, from: Data(#"{"title":"Hi"}"#.utf8)))?.title == "Hi")
func asked(_ url: URL, _ name: String) -> String? { URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value }
let tapped = WidgetAction.tell("shortcut:a+b/ü").link(player)
check("a tap opens the app and says what to do", tapped.host == "livecontainer-launch" && asked(tapped, "bundle-name") == "Player.app"
    && asked(tapped, "container-folder-name") == "one" && asked(tapped, "td-do").flatMap { Data(base64Encoded: $0) } == Data("shortcut:a+b/ü".utf8))
check("nothing but what is known is asked of an app", WidgetAction("screen") == .open && WidgetAction("rm") == .open && WidgetAction("next") == .tell("next"))
check("a name never leads out of the folder", WidgetPlace.folder(of: "..", in: web("file:///a")) == nil && WidgetPlace.folder(of: "a/b", in: web("file:///a")) == nil)
check("it looks again when the song is over", WidgetRules.nextLook(says(playing: true), now: clock) == clock.addingTimeInterval(73)
    && WidgetRules.nextLook(nil, now: clock) == clock.addingTimeInterval(1800))

// websites: the address
check("an address without https", SiteRules.address(" miruro.tv ")?.absoluteString == "https://miruro.tv")
check("a pasted address stays as it is", SiteRules.address("http://example.com/a?b=c")?.absoluteString == "http://example.com/a?b=c")
check("not addresses", ["", "hello", "two words.com", "ftp://example.com", "https://", "javascript:alert(1)"].allSatisfy { SiteRules.address($0) == nil })
let shop = URL(string: "https://www.shop.co.uk/start")!
func web(_ address: String) -> URL { URL(string: address)! }
check("one owner, one site", SiteRules.isSameSite(shop, web("https://pay.shop.co.uk/x")) && !SiteRules.isSameSite(shop, web("https://other.co.uk")))
check("numbers are whole addresses", !SiteRules.isSameSite(web("http://10.0.0.1"), web("http://20.0.0.1")))
check("the same website is the same app", SiteRules.bundleID(for: shop) == SiteRules.bundleID(for: web("https://shop.co.uk"))
    && SiteRules.bundleID(for: shop) == "io.github.seifonyx.tandem.site.shop.co.uk")

// websites: where links go
func way(_ address: String, tapped: Bool, window: Bool = false, from page: URL? = shop) -> SiteRules.Way {
    SiteRules.way(to: web(address), from: page, start: shop, isTapped: tapped, isNewWindow: window)
}
check("its own links stay", way("https://help.shop.co.uk/a", tapped: true) == .here && way("https://shop.co.uk/a", tapped: true, window: true) == .here)
check("a tapped link to another site leaves", way("https://news.com", tapped: true) == .outside && way("https://news.com", tapped: true, window: true) == .outside)
check("signing in elsewhere stays", way("https://accounts.google.com/x", tapped: false) == .here)
check("and links there stay too", way("https://accounts.google.com/y", tapped: true, from: web("https://accounts.google.com/x")) == .here)
check("a window by itself is never opened", way("https://ads.com", tapped: false, window: true) == .never)
check("a window for signing in is", way("https://discord.com/oauth2/authorize?x=1", tapped: false, window: true) == .here
    && way("https://github.com/login/oauth/authorize", tapped: true) == .here)
check("the same sites are other sites otherwise", way("https://discord.com/invite/x", tapped: true) == .outside && way("https://x.com/a", tapped: false, window: true) == .never)
check("another app by itself never opens, tapped it does", way("itms-apps://x", tapped: false) == .never && way("mailto:a@b.com", tapped: true) == .outside)

// websites: name and icon
let head = """
<head><TITLE>Miruro &middot; Watch &amp; more</TITLE><meta name="apple-mobile-web-app-title" content="Tom &amp; Co">
<link rel='icon' sizes='96x96' href='/small.png'><link rel="icon" href="/x.svg" sizes="512x512">
<link rel="apple-touch-icon" href="/touch.png?v=1"><link rel="apple-touch-icon" sizes="512x512" href="big.png">
<link rel="manifest" href="/app.webmanifest"></head>
"""
let page = SiteRules.read(head, at: web("https://a.tv/start/"))
check("the name a site wants on the Home Screen", page.name == "Tom & Co")
check("the largest icon first, no drawings", page.icons.map(\.absoluteString) == ["https://a.tv/start/big.png", "https://a.tv/touch.png?v=1", "https://a.tv/small.png"])
check("the colour of the site", SiteRules.read("<meta name='theme-color' content='#080808'>", at: shop).color == [8, 8, 8].map { Double($0) / 255 }
    && SiteRules.color("#fff") == [1, 1, 1] && SiteRules.color("red") == nil && SiteRules.color("#12345") == nil)
check("a white logo is never on white", SiteRules.backdrop(logo: 1, site: [0.03, 0.03, 0.03]) == [0.03, 0.03, 0.03]
    && SiteRules.brightness(SiteRules.backdrop(logo: 1, site: [1, 1, 1])) < 0.2 && SiteRules.brightness(SiteRules.backdrop(logo: 1, site: nil)) < 0.2)
check("a dark logo is on something light", SiteRules.backdrop(logo: 0.1, site: [0, 0, 0]) == [1, 1, 1] && SiteRules.backdrop(logo: 0.1, site: nil) == [1, 1, 1])
check("the manifest is found", page.manifest?.absoluteString == "https://a.tv/app.webmanifest")
check("a title is cut at its first sign", SiteRules.read("<title>\n News - The best | Site</title>", at: shop).name == "News")
check("nothing to read: the address", SiteRules.read("", at: shop) == SiteRules.Page(name: "shop.co.uk", icons: [], manifest: nil))
let manifest = Data(#"{"icons":[{"src":"/i/192.png","sizes":"192x192"},{"src":"b.svg","sizes":"512x512"},{"src":"512.png","sizes":"512x512"}]}"#.utf8)
check("icons of a manifest", SiteRules.icons(inManifest: manifest, at: web("https://a.tv/m/x.json")).map(\.absoluteString) == ["https://a.tv/m/512.png", "https://a.tv/i/192.png"])

// extensions: where one comes from
check("links to extensions", ExtensionRules.source("https://addons.mozilla.org/en-US/firefox/addon/darkreader/?src=x") == .mozilla("darkreader")
    && ExtensionRules.source("github.com/uBlockOrigin/uBOL-home") == .github("uBlockOrigin/uBOL-home")
    && ExtensionRules.source("https://a.com/b/tool.XPI") == .file(web("https://a.com/b/tool.XPI")))
let tapRule = ((try? JSONSerialization.jsonObject(with: Data(ExtensionRules.tapAds.utf8))) as? [[String: Any]])?.first?["trigger"] as? [String: Any]
let tapFilter = tapRule?["url-filter"] as? String ?? "nothing"
check("the script that takes taps is known by its name, wherever it comes from", "https://any.example/tag.min.js".range(of: tapFilter, options: .regularExpression) != nil
    && "https://any.example/js/tag.min.js".range(of: tapFilter, options: .regularExpression) == nil
    && "https://any.example/hashtag.min.js".range(of: tapFilter, options: .regularExpression) == nil)
check("the Chrome Web Store and a page are none", ExtensionRules.source("https://chromewebstore.google.com/detail/x/abc") == nil && ExtensionRules.source("https://a.com") == nil)
check("a source is found again", ExtensionRules.Source(stored: ExtensionRules.Source.github("a/b").stored!) == .github("a/b") && ExtensionRules.Source(stored: "file:x") == nil)
func files(_ names: String...) -> [GitHubReleases.File] { names.map { .init(name: $0, url: web("https://a.com/" + $0)) } }
check("the one for Safari first", ExtensionRules.pick(files("u.chromium.zip", "u.firefox.signed.xpi", "u.safari.zip"))?.name == "u.safari.zip")
check("the newer kind for Chrome", ExtensionRules.pick(files("CHANGELOG.md", "d-chrome.zip", "d-chrome-mv3.zip", "d-thunderbird.xpi"))?.name == "d-chrome-mv3.zip")
check("nothing to pick", ExtensionRules.pick(files("App.ipa", "source.zip")) == nil)
let shelf = Data(#"{"type":"extension","current_version":{"version":"4.1","file":{"url":"https://a.com/d.xpi"}}}"#.utf8)
check("an extension on Mozilla's site", ExtensionRules.mozilla(shelf)?.version == "4.1" && ExtensionRules.mozilla(Data("{}".utf8)) == nil)

// extensions: the file
func little(_ value: Int, _ size: Int) -> [UInt8] { (0..<size).map { UInt8(value >> (8 * $0) & 255) } }
func zipped(_ names: [String], isLink: Bool = false) -> Data {
    let start: [UInt8] = [0x50, 0x4b, 3, 4] + [UInt8](repeating: 0, count: 26)
    var list: [UInt8] = []
    for name in names {
        list += [0x50, 0x4b, 1, 2]
        list += [UInt8](repeating: 0, count: 24)
        list += little(name.utf8.count, 2)
        list += [UInt8](repeating: 0, count: 8)
        list += little(isLink ? 0xA1ED << 16 : 0, 4)
        list += little(0, 4)
        list += Array(name.utf8)
    }
    var end: [UInt8] = [0x50, 0x4b, 5, 6, 0, 0, 0, 0]
    end += little(names.count, 2)
    end += little(names.count, 2)
    end += little(list.count, 4)
    end += little(start.count, 4)
    end += [0, 0]
    return Data(start + list + end)
}
check("the names in a zip", ExtensionRules.safeNames(inZip: zipped(["manifest.json", "js/a..b.js"])) == ["manifest.json", "js/a..b.js"])
check("a zip that writes elsewhere is refused", [["../a"], ["a", "b/../../c"], ["/etc/a"], ["..\\a"]].allSatisfy { ExtensionRules.safeNames(inZip: zipped($0)) == nil }
    && ExtensionRules.safeNames(inZip: zipped(["a"], isLink: true)) == nil && ExtensionRules.safeNames(inZip: Data("no".utf8)) == nil)
var crx = Data("Cr24".utf8)
crx.append(contentsOf: little(3, 4))
crx.append(contentsOf: little(5, 4))
crx.append(contentsOf: [1, 2, 3, 4, 5])
crx.append(zipped(["a"]))
check("the zip in Chrome's kind", ExtensionRules.zipStart(crx) == 17 && ExtensionRules.zipStart(zipped(["a"])) == 0 && ExtensionRules.zipStart(Data("<html><body>not found".utf8)) == nil)
let about = Data(#"{"manifest_version":2,"name":"__MSG_extName__","version":"1.2","default_locale":"en","background":{"scripts":["b.js"]}}"#.utf8)
let told = ExtensionRules.manifest(about)
check("what an extension says of itself", told == .init(name: "__MSG_extName__", version: "1.2", language: "en") && ExtensionRules.manifest(Data(#"{"manifest_version":3,"name":"a","version":"1","theme":{}}"#.utf8)) == nil)
check("its name in words", ExtensionRules.name("__MSG_extName__", messages: Data(#"{"extname":{"message":"Tool"}}"#.utf8)) == "Tool" && ExtensionRules.name("Plain", messages: nil) == "Plain"
    && ExtensionRules.name("__MSG_a__", messages: nil) == "a")
func background(_ manifest: Data) -> [String: Any]? {
    ExtensionRules.adapted(manifest).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["background"] as? [String: Any]
}
check("an older one may rest", background(about)?["persistent"] as? Bool == false && background(about)?["scripts"] as? [String] == ["b.js"])
let worker = background(Data(#"{"manifest_version":3,"background":{"service_worker":"w.js","type":"module"}}"#.utf8))
check("a service worker becomes a page", worker?["scripts"] as? [String] == ["w.js"] && worker?["service_worker"] == nil && worker?["type"] as? String == "module")
check("one that is right stays", background(Data(#"{"background":{"scripts":["a"],"persistent":false}}"#.utf8)) == nil && background(Data("{}".utf8)) == nil)
check("a folder's name", ExtensionRules.folder("github:uBlockOrigin/uBOL-home") == "github-ublockorigin-ubol-home" && ExtensionRules.folder("../é") == "----")
func hide(_ what: String, _ filter: String = "^https?://") -> [String: Any] { ["trigger": ["url-filter": filter], "action": ["type": "css-display-none", "selector": what]] }
var long: [[String: Any]] = (0..<4500).map { hide(".ad\($0)") }
long += [hide("a[href^=\"//x\"]"), ["trigger": ["url-filter": "good"], "action": ["type": "ignore-previous-rules"]], hide("#late"), hide(".x", "shop")]
let groups = (try? JSONSerialization.data(withJSONObject: long)).flatMap(ExtensionRules.grouped).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? []
let said = groups.map { ($0["action"] as? [String: String])?["selector"] ?? "-" }
let filters = groups.map { ($0["trigger"] as? [String: String])?["url-filter"] ?? "" }
check("the rules that hide are put into groups, in their order", said.map { $0.split(separator: ",").count } == [2000, 2000, 500, 1, 1, 1, 1] && said[4...] == ["-", "#late", ".x"])
check("each group has its own way to say everywhere", Set(filters).count == groups.count && filters.allSatisfy { !$0.hasPrefix("^") || "https://t.co/".range(of: $0, options: .regularExpression) != nil })
func set(_ ads: String?, _ items: [String]) -> ExtensionRules.Chosen { .init(ads: ads, items: items.map { .init(id: String($0.prefix(1)), name: $0, version: $0) }) }
check("a newer list or extension is no new choice, so an open website is left alone", set("1", ["a1"]).isSameChoice(as: set("2", ["a2"])))
check("turning something on or off is one", ![set(nil, ["a1"]), set("1", []), set("1", ["a1", "b1"])].contains { $0.isSameChoice(as: set("1", ["a1"])) })
check("an error page is no list of ads", !ExtensionRules.isAdList(Data("<html>".utf8)) && !ExtensionRules.isAdList(Data("[]".utf8)))

// icons on the Home Screen
let clip = HomeScreenProfile.Icon(id: "My App.app", name: "Tom & Co", png: Data([1, 2]), link: WidgetAction.open.link(WidgetApp(id: "My App.app", name: "", bundleID: "", container: "C1", version: "")))
func profile(_ icons: [HomeScreenProfile.Icon]) -> [String: Any] {
    (try? HomeScreenProfile.make(icons)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
}
let clips = profile([clip])["PayloadContent"] as? [[String: Any]] ?? []
check("an icon opens its app in Tandem", clips.count == 1 && clips[0]["Label"] as? String == "Tom & Co" && clips[0]["Icon"] as? Data == Data([1, 2])
    && clips[0]["URL"] as? String == "livecontainer://livecontainer-launch?bundle-name=My%20App.app&container-folder-name=C1")
check("the next profile takes the place of the last", profile([])["PayloadIdentifier"] as? String == profile([clip])["PayloadIdentifier"] as? String
    && HomeScreenProfile.uuid("a") == HomeScreenProfile.uuid("a") && HomeScreenProfile.uuid("a") != HomeScreenProfile.uuid("b"))
let many = ["a", "b", "c"].map { WidgetApp(id: $0, name: $0, bundleID: $0, container: nil, version: "1") }
check("the widget of all apps", WidgetRules.shown(many, chosen: [], places: 2).map(\.id) == ["a", "b"] && WidgetRules.shown(many, chosen: ["c", "gone", "a"], places: 8).map(\.id) == ["c", "a"])

// the updater's own update
let print64 = String(repeating: "a1", count: 32)
func offer(_ build: Int, _ url: String = "https://example.com/u.zip", sha: String = print64, tandem: String? = nil, settings: [String: String]? = nil) -> UpdaterOffer {
    UpdaterOffer(build: build, url: URL(string: url)!, sha256: sha, tandem: tandem, settings: settings)
}
func wants(_ o: UpdaterOffer, _ inside: Int = 3, _ copy: Int = 0, broken: Int = 0) -> Bool { UpdaterRules.wants(o, inside: inside, copy: copy, broken: broken, tandem: "4.1.0") }
check("a newer updater is wanted, the same or an older one isn't", wants(offer(4)) && !wants(offer(3)) && !wants(offer(4), 3, 4) && wants(offer(5), 3, 4))
check("one that didn't start isn't fetched again, a newer one is", !wants(offer(4), broken: 4) && wants(offer(5), broken: 4))
check("no fingerprint or no https, no updater", !wants(offer(4, sha: "abc")) && !wants(offer(4, "http://example.com/u.zip")))
check("one for a newer Tandem waits", !wants(offer(4, tandem: "4.2")) && wants(offer(4, tandem: "4.1.0")) && wants(offer(4, tandem: "4.0.9")))
check("a copy goes when Tandem brings the same or a newer one", UpdaterRules.isLeftOver(copy: 4, inside: 4) && !UpdaterRules.isLeftOver(copy: 5, inside: 4) && !UpdaterRules.isLeftOver(copy: 0, inside: 4))
check("only its sign-in settings, and no second line", UpdaterRules.settings(offer(1, settings: ["customAnisetteUserAgent": "akd/1.0", "menuAnisetteURL": "https://x", "customAnisetteClientInfo": "a\nb", "customAnisetteLocale": ""])) == ["customAnisetteUserAgent": "akd/1.0"])
let written = #"{"build":4,"url":"https://example.com/u.zip","sha256":"\#(print64)","more":1}"#
check("the file on GitHub is read", (try? JSONDecoder().decode(UpdaterOffer.self, from: Data(written.utf8))) == offer(4))
let lastDay = Date(timeIntervalSince1970: 1_798_000_000)
let signedProfile = Data([0x30, 0x82, 0]) + (try! PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": lastDay], format: .xml, options: 0)) + Data([1, 2, 3])
check("the last day is read from the signed profile", UpdaterRules.end(ofProfile: signedProfile) == lastDay && UpdaterRules.end(ofProfile: Data("no".utf8)) == nil)
let renewals = Data(#"{"activeApps":[],"lastUpdated":820335012,"allApps":[{"name":"Setpoint","bundleIdentifier":"app.setpoint.ios","expirationDate":1,"refreshedDate":1},{"name":"Tandem","bundleIdentifier":"com.kdt.livecontainer","expirationDate":820939810.5,"refreshedDate":820335010,"tintColorHex":null}]}"#.utf8)
check("the last day after a renewal on the phone", UpdaterRules.end(ofRenewals: renewals) == Date(timeIntervalSinceReferenceDate: 820_939_810.5)
    && UpdaterRules.end(ofRenewals: renewals, app: "another") == nil && UpdaterRules.end(ofRenewals: Data("{}".utf8)) == nil)
check("warned two days before and on the last day", UpdaterRules.warnings(end: lastDay, now: lastDay.addingTimeInterval(-7 * 86400)).count == 2
    && UpdaterRules.warnings(end: lastDay, now: lastDay.addingTimeInterval(-86400)) == [lastDay.addingTimeInterval(-12 * 3600)] && UpdaterRules.warnings(end: lastDay, now: lastDay).isEmpty)

// how Tandem's own update ended
let widgetPath = "/private/var/containers/Bundle/Application/NEW/LiveContainer.app/PlugIns/TandemWidget.appex"
let began = OwnInstall(version: "4.0.12", place: "OLD", at: 1000)
func ended(_ here: String, after seconds: Double) -> OwnInstall.Outcome? { began.outcome(here: here, running: "4.0.12", now: Date(timeIntervalSince1970: 1000 + seconds)) }
check("the folder of an installation", OwnInstall.place(of: widgetPath) == "NEW" && OwnInstall.place(of: "/var/Application/NEW/LiveContainer.app") == "NEW" && OwnInstall.place(of: "/tmp") == nil)
check("a new folder: it was updated, however late one looks", ended("NEW", after: 20) == .done("4.0.12") && ended("NEW", after: 9e6) == .done("4.0.12"))
check("the old folder: still at it, then it didn't work, then nobody asks", ended("OLD", after: 60) == .running && ended("OLD", after: 200) == .failed("4.0.12") && ended("OLD", after: 9e6) == nil)
check("what the updater writes is read", (try? JSONDecoder().decode(OwnInstall.self, from: Data(#"{"version":"4.0.12","place":"OLD","at":1000}"#.utf8))) == began)

// an app that rests while nobody sees it
func rests(_ hidden: Double = 60, playing: Bool? = false, says: Bool = true, sound: Bool = false, known: Bool = false) -> Bool {
    StageRest.begins(hiddenFor: hidden, patience: StageRest.patience, isPlaying: playing, says: says, isSound: sound, isSoundKnown: known)
}
check("an app rests after a while, not at once", rests() && !rests(10))
check("what plays never rests, nor one that hasn't said", !rests(playing: true) && !rests(playing: nil))
check("a sound nobody claims keeps all of them going", !rests(sound: true) && rests(sound: true, known: true))
check("a website can't say whether it plays, so it only rests in silence", !rests(says: false, sound: true, known: true) && rests(says: false))
func ends(_ away: Double = 7200, playing: Bool? = false, says: Bool = true, can: Bool = true) -> Bool { StageRest.mayEnd(awayFor: away, isPlaying: playing, says: says, canReopen: can) }
check("an app nobody touched for an hour may end for its update", ends() && !ends(1800))
check("never one that plays, can't say so, or couldn't open again", !ends(playing: true) && !ends(playing: nil) && !ends(says: false) && !ends(can: false))

// the line about renewals
let nowIs = Date(timeIntervalSince1970: 1_798_000_000)
func profile(made: Double, ends: Double) -> Data {
    Data([0x30]) + (try! PropertyListSerialization.data(fromPropertyList: ["CreationDate": nowIs.addingTimeInterval(made * 3600), "ExpirationDate": nowIs.addingTimeInterval(ends * 3600)], format: .xml, options: 0))
}
func renewals(made: Double, ends: Double) -> Data {
    Data(#"{"allApps":[{"bundleIdentifier":"com.kdt.livecontainer","refreshedDate":\#(nowIs.timeIntervalSinceReferenceDate + made * 3600),"expirationDate":\#(nowIs.timeIntervalSinceReferenceDate + ends * 3600)}]}"#.utf8)
}
func report(_ hours: Double, done: Bool, _ reason: String = "no Wi-Fi") -> Data {
    Data(#"{"tried":\#(nowIs.timeIntervalSince1970 + hours * 3600),"isDone":\#(done),"reason":"\#(reason)","done":1}"#.utf8)
}
func hours(_ hours: Double) -> Date { nowIs.addingTimeInterval(hours * 3600) }
check("installed and never renewed: from the profile", Renewal.state(profile: profile(made: -5, ends: 163), renewals: nil, report: nil, now: nowIs) == .good(last: hours(-5), until: hours(163)))
check("renewed on the phone: the later one counts", Renewal.state(profile: profile(made: -50, ends: 118), renewals: renewals(made: -3, ends: 165), report: report(-3, done: true), now: nowIs) == .good(last: hours(-3), until: hours(165)))
check("a renewal that failed since is told with its reason", Renewal.state(profile: profile(made: -50, ends: 118), renewals: renewals(made: -26, ends: 142), report: report(-2, done: false), now: nowIs) == .failed(at: hours(-2), why: "no Wi-Fi", until: hours(142)))
check("one that failed before the last good one isn't", Renewal.state(profile: nil, renewals: renewals(made: -1, ends: 167), report: report(-2, done: false), now: nowIs)?.isGood == true)
check("another app that failed in the same go says nothing about Tandem", Renewal.state(profile: nil, renewals: renewals(made: -2, ends: 166), report: report(-1.95, done: false), now: nowIs)?.isGood == true)
check("two days left are said, nothing known isn't", Renewal.state(profile: profile(made: -140, ends: 28), renewals: nil, report: nil, now: nowIs) == .soon(until: hours(28)) && Renewal.state(profile: nil, renewals: Data("{}".utf8), report: nil, now: nowIs) == nil)

// the updater finds a newer Tandem in Tandem's own list
func offer(_ versions: [(String, String)], installed: String = "4.0.12", app: String = "com.kdt.livecontainer") -> TandemOffer? {
    let all = versions.map { #"{"version":"\#($0.0)","downloadURL":"\#($0.1)","size":5,"sha256":"AB"}"# }.joined(separator: ",")
    return TandemOffer(list: Data(#"{"name":"Tandem","apps":[{"bundleIdentifier":"\#(app)","versions":[\#(all)]}]}"#.utf8), installed: installed)
}
let ours = "https://github.com/Seifonyx/Tandem/releases/download/v4.1.0/Tandem.ipa"
check("a newer Tandem is found", offer([("4.1.0", ours), ("4.0.12", ours)]) == offer([("4.0.12", ours), ("4.1.0", ours)]) && offer([("4.1.0", ours)])?.version == "4.1.0" && offer([("4.1.0", ours)])?.sha256 == "ab")
check("the same or an older one isn't offered", offer([("4.1.0", ours)], installed: "4.1.0") == nil && offer([("4.1.0", ours)], installed: "4.1") == nil && offer([("4.0.8", ours)]) == nil)
check("4.10 is newer than 4.9", TandemOffer.isNewer("4.10.0", than: "4.9.3") && !TandemOffer.isNewer("4.9.3", than: "4.10.0") && !TandemOffer.isNewer("new", than: "4.0"))
check("only Tandem's own releases", offer([("4.1.0", "https://example.com/Tandem.ipa")]) == nil && offer([("4.1.0", "https://github.com/Seifonyx/Tandem/releases/download/../../x")]) == nil && offer([("4.1.0", ours)], app: "other") == nil)
check("a broken list offers nothing", TandemOffer(list: Data("<html>".utf8), installed: "4.0.12") == nil)

// downloads and the size of the text on websites
check("a download can't lead outside its folder", SiteRules.fileName("../../a.txt") == "-..-a.txt" && SiteRules.fileName("..") == "Download" && SiteRules.fileName("") == "Download" && SiteRules.fileName("Bill 12.pdf") == "Bill 12.pdf")
check("a very long name is cut and keeps its ending", SiteRules.fileName(String(repeating: "a", count: 400) + ".pdf") == String(repeating: "a", count: 60) + ".pdf")
check("a PDF or picture is a file, a page isn't", SiteRules.isFile("application/pdf") && SiteRules.isFile("image/png") && !SiteRules.isFile("text/html") && !SiteRules.isFile(nil))

// a backup: one locked file, there and back
let playground = FileManager.default.temporaryDirectory.appendingPathComponent("tandem-backup-check-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: playground) }
func write(_ path: String, _ text: String) {
    let place = playground.appendingPathComponent(path)
    try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data(text.utf8).write(to: place)
}
func read(_ path: String) -> String? { (try? Data(contentsOf: playground.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) } }
func isAt(_ path: String) -> Bool { FileManager.default.fileExists(atPath: playground.appendingPathComponent(path).path) }
let phone = BackupPlaces(home: playground.appendingPathComponent("home"), group: playground.appendingPathComponent("group"))
let song = String(repeating: "la la la ", count: 400_000)
write("home/Applications/Vesper.app/Info.plist", "vesper 1")
write("home/Applications/Vesper.app.tandem-old/Info.plist", "older")
write("home/Data/Application/C1/Documents/song.mp3", song)
write("home/Data/Application/C1/Library/Caches/thrown.bin", "cache")
write("home/Data/Application/C1/tmp/thrown.bin", "tmp")
write("home/Data/Application/C1/.tandem-state", "now")
write("home/Data/AppGroup/G1/shared.db", "shared")
write("home/Tandem/tandem.log", "log")
write("home/Tandem/Extensions/a.json", "{}")
write("home/SideStore/Documents/secret", "never")
write("group/Tweaks/one.dylib", "tweak")
try! FileManager.default.createSymbolicLink(atPath: playground.appendingPathComponent("home/Data/Application/C1/Documents/link").path, withDestinationPath: phone.home.path + "/Data/AppGroup")
let listed = try! BackupFiles.list(phone), names = Set(listed.map(\.path))
check("a backup has the apps, their data, the shared storage and the tweaks", ["home/Applications/Vesper.app/Info.plist", "home/Data/Application/C1/Documents/song.mp3", "home/Data/AppGroup/G1/shared.db", "home/Tandem/Extensions/a.json", "group/Tweaks/one.dylib"].allSatisfy(names.contains))
check("and never the updater's sign-in, caches or what is left of an update", !names.contains { $0.contains("SideStore") || $0.contains("thrown") || $0.contains("tandem-old") || $0.contains("tandem-state") || $0.contains("tandem.log") }
    && names.contains("home/Data/Application/C1/Library/Caches"))
check("a link into Tandem's own storage fits another phone", listed.first { $0.kind == .link }?.target == "@home/Data/AppGroup"
    && BackupRules.unpacked("@home/Data", ["home": "/var/NEW"]) == "/var/NEW/Data" && BackupRules.packed("/private/var/OLD/x", ["home": "/var/OLD"]) == "@home/x" && BackupRules.packed("../x", ["home": "/var/OLD"]) == "../x")
check("nothing can lead outside", !BackupRules.isSafe("home/Applications/../../x") && !BackupRules.isSafe("home/SideStore/x") && !BackupRules.isSafe("/etc/x") && !BackupRules.isSafe("home/Tweaks/") && BackupRules.isSafe("home/Tweaks/a b.dylib"))

func seal(_ password: String, _ head: BackupHead) -> BackupSeal { try! BackupLock.seal(password, head) }
let lockHead = BackupHead(rounds: 1000, salt: Data(repeating: 7, count: 16)), backup = playground.appendingPathComponent("a.tandembackup")
let aboutIt = BackupAbout(made: Date(timeIntervalSince1970: 1_798_000_000), tandem: "4.1.0", apps: [.init(name: "Vesper", version: "1")], files: listed.count, bytes: 5)
do {
    FileManager.default.createFile(atPath: backup.path, contents: nil)
    let file = try FileHandle(forWritingTo: backup), writer = try BackupWriter(file, head: lockHead, seal: seal("correct horse", lockHead))
    try writer.add(.about, JSONEncoder().encode(aboutIt))
    try writer.add(.secrets, Data("sign-ins".utf8))
    try BackupFiles.save(listed, phone, to: writer) { _ in }
    try writer.finish()
    try file.close()
} catch { check("a backup is written: \(error)", false) }
let whole = (try? Data(contentsOf: backup)) ?? Data()
check("it is smaller than what is in it, and nothing in it can be read", whole.count > 100 && whole.count < song.count / 2 && whole.range(of: Data("Vesper".utf8)) == nil && whole.range(of: Data("sign-ins".utf8)) == nil)
@discardableResult func restore(_ data: Data, _ password: String = "correct horse", into folder: String = "work/new") throws -> (BackupAbout, String, Int) {
    let copy = playground.appendingPathComponent("copy")
    try data.write(to: copy)
    let file = try FileHandle(forReadingFrom: copy)
    defer { try? file.close() }
    let head = try BackupReader.head(of: file), reader = BackupReader(file, head: head, seal: seal(password, head))
    let first = try reader.next()
    let about = try JSONDecoder().decode(BackupAbout.self, from: reader.take(Int(first.size)))
    let second = try reader.next()
    let secrets = String(decoding: try reader.take(Int(second.size)), as: UTF8.self)
    return (about, secrets, try BackupFiles.unpack(reader, into: playground.appendingPathComponent(folder), phone) { _ in })
}
func fault(_ data: Data, _ password: String = "correct horse") -> BackupProblem? {
    defer { try? FileManager.default.removeItem(at: playground.appendingPathComponent("broken")) }
    do { try restore(data, password, into: "broken"); return nil } catch { return error as? BackupProblem ?? .notABackup }
}
check("a wrong password opens nothing", fault(whole, "correct horsf") == .wrongPassword)
check("another file isn't a backup, a newer kind is said to be one", fault(Data(repeating: 1, count: 100)) == .notABackup && fault(Data()) == .notABackup && fault(BackupHead.magic + [9] + Data(count: 40)) == .newer)
check("one that is cut short or longer is noticed", fault(whole.dropLast(1)) == .broken && fault(whole.prefix(whole.count / 2)) == .broken && fault(whole + [0]) == .broken)
var bent = whole
bent[bent.count - 30] ^= 1
check("one changed bit is noticed", fault(bent) == .broken)

// back onto a phone where things went on
write("home/Applications/Vesper.app/Info.plist", "vesper 2")
write("home/Applications/New.app/Info.plist", "new")
write("home/Data/Application/C1/Documents/song.mp3", "gone")
write("home/Data/Application/C1/Documents/later.txt", "later")
let swap = BackupSwap(folder: playground.appendingPathComponent("work"), places: phone)
if let back = try? restore(whole) {
    check("what it is, the sign-ins and every file come back", back.0 == aboutIt && back.1 == "sign-ins" && back.2 == listed.count && read("work/new/home/Data/Application/C1/Documents/song.mp3") == song)
} else { check("a backup is read again", false) }
check("until then nothing was touched", read("home/Applications/Vesper.app/Info.plist") == "vesper 2")
// iOS ends Tandem in the middle: the app is exchanged, its data only set aside
let mover = FileManager.default
func at(_ path: String) -> URL { playground.appendingPathComponent(path) }
try? mover.createDirectory(at: at("half"), withIntermediateDirectories: true)
try? mover.copyItem(at: at("work/new"), to: at("half/new"))
write("half/swap.json", #"[{"path":"home/Applications/Vesper.app"},{"path":"home/Data/Application/C1"},{"path":"group/Tweaks/one.dylib"}]"#)
for path in ["home/Applications", "home/Data/Application"] { try? mover.createDirectory(at: at("half/old/" + path), withIntermediateDirectories: true) }
try? mover.moveItem(at: at("home/Applications/Vesper.app"), to: at("half/old/home/Applications/Vesper.app"))
try? mover.moveItem(at: at("half/new/home/Applications/Vesper.app"), to: at("home/Applications/Vesper.app"))
try? mover.moveItem(at: at("home/Data/Application/C1"), to: at("half/old/home/Data/Application/C1"))
check("cut off in the middle, everything is as it was before", BackupSwap(folder: at("half"), places: phone).recover() && read("home/Applications/Vesper.app/Info.plist") == "vesper 2"
    && read("home/Data/Application/C1/Documents/later.txt") == "later" && read("group/Tweaks/one.dylib") == "tweak" && !isAt("half"))
// ended once more while it was being taken back: the app is back already, its data isn't
write("half2/swap.json", #"[{"path":"home/Applications/Vesper.app"},{"path":"home/Data/Application/C1"}]"#)
write("half2/new/home/Applications/Vesper.app/Info.plist", "vesper 1")
write("half2/new/home/Data/Application/C1/Documents/song.mp3", "x")
try? mover.createDirectory(at: at("half2/old/home/Data/Application"), withIntermediateDirectories: true)
try? mover.moveItem(at: at("home/Data/Application/C1"), to: at("half2/old/home/Data/Application/C1"))
check("cut off while taking it back, nothing is lost", BackupSwap(folder: at("half2"), places: phone).recover() && read("home/Applications/Vesper.app/Info.plist") == "vesper 2"
    && read("home/Data/Application/C1/Documents/later.txt") == "later" && !isAt("half2"))
// the place is taken, so what was set aside can't go back
write("half3/swap.json", #"[{"path":"home/Applications/New.app"}]"#)
write("half3/new/home/Applications/New.app/Info.plist", "x")
write("half3/old/home/Applications/New.app/Info.plist", "only copy")
check("what can't go back is kept", !BackupSwap(folder: at("half3"), places: phone).recover() && read("half3/old/home/Applications/New.app/Info.plist") == "only copy" && isAt("half3/swap.json"))
let exchanged = try? swap.run()
check("then it is exchanged, and what isn't in the backup stays", exchanged == 5 && read("home/Applications/Vesper.app/Info.plist") == "vesper 1" && read("home/Data/Application/C1/Documents/song.mp3") == song
    && !isAt("home/Data/Application/C1/Documents/later.txt") && read("home/Applications/New.app/Info.plist") == "new" && read("home/SideStore/Documents/secret") == "never" && read("home/Tandem/tandem.log") == "log")
check("a finished one isn't taken back", !swap.recover() && !isAt("work") && read("home/Applications/Vesper.app/Info.plist") == "vesper 1")
// one of them can't be moved: what was already exchanged goes back
write("work2/new/home/Applications/New.app/Info.plist", "newer")
write("work2/new/group/Tweaks/two.dylib", "x")
check("one storage missing: nothing changes", (try? BackupSwap(folder: at("work2"), places: BackupPlaces(home: phone.home, group: nil)).run()) == nil && read("home/Applications/New.app/Info.plist") == "new")
// a backup that makes itself: copied while the apps are used
do {
    let source = BackupPlaces(home: at("live/home"), group: at("live/group")), folder = at("live/work")
    write("live/home/Applications/Vesper.app/Info.plist", "vesper 1")
    write("live/home/Data/Application/C1/Documents/song.mp3", song)
    write("live/home/Data/Application/C1/tmp/x", "tmp")
    write("live/home/Data/Application/C1/Library/WebKit/WebExtensions/Default/a/ContentRuleListAbC123", "half")
    write("live/home/Data/Application/C1/Library/WebKit/WebExtensions/Default/a/State.plist", "state")
    write("live/group/Tweaks/one.dylib", "tweak")
    try FileManager.default.createSymbolicLink(atPath: at("live/home/Data/Application/C1/Documents/link").path, withDestinationPath: source.home.path + "/Data")
    let snapshot = BackupSnapshot(folder: folder, places: source)
    check("every app, its data and every tweak is copied as one", snapshot.left() == ["home/Applications/Vesper.app", "home/Data/Application/C1", "group/Tweaks/one.dylib"])
    let outcomes = try snapshot.left().map { try snapshot.copy($0) }
    check("they are copied", outcomes.allSatisfy { $0 == .copied } && snapshot.left().isEmpty && read("live/work/home/Data/Application/C1/Documents/song.mp3") == song && !isAt("live/work/home/Data/Application/C1/tmp/x"))
    check("what WebKit left half written stays out", !isAt("live/work/home/Data/Application/C1/Library/WebKit/WebExtensions/Default/a/ContentRuleListAbC123") && isAt("live/work/home/Data/Application/C1/Library/WebKit/WebExtensions/Default/a/State.plist"))
    write("live/home/Data/Application/C1/Documents/song.mp3", "changed later")
    let later = BackupSnapshot(folder: folder, places: source)
    check("after a new start it goes on with what was copied", later.left().isEmpty && later.copied.count == 3)
    write("live/home/Data/Application/C2/a.txt", "new")
    check("an app that came later is copied too", try later.left() == ["home/Data/Application/C2"] && later.copy("home/Data/Application/C2") == .copied)

    let key = try BackupLock.key("correct horse", rounds: 1000, salt: Data(repeating: 7, count: 16))
    let one = BackupHead(rounds: key.rounds, salt: key.salt, own: Data(repeating: 1, count: 16)), two = BackupHead(rounds: key.rounds, salt: key.salt, own: Data(repeating: 2, count: 16))
    let entries = later.entries(), bytes = entries.reduce(0) { $0 + $1.size }
    let about = BackupAbout(made: Date(timeIntervalSince1970: 1_798_000_000), tandem: "4.2.0", apps: [], files: entries.count, bytes: bytes)
    var part = 0.0, isForward = true
    let file = at("live/a.tandembackup")
    try BackupFile.write(to: file, head: one, seal: BackupLock.seal(key, one), about: about, secrets: Data("sign-ins".utf8), entries: entries, from: later.copies, isWhole: true) {
        isForward = isForward && $0 >= part
        part = $0
    }
    check("its progress goes from start to end", isForward && part == 1)
    let made = try Data(contentsOf: file), back = try restore(made, into: "live/back")
    check("the password alone opens it", back.0 == about && back.1 == "sign-ins" && back.2 == entries.count)
    check("it has the files as they were when they were copied", try read("live/back/home/Data/Application/C1/Documents/song.mp3") == song && read("live/back/home/Data/Application/C2/a.txt") == "new"
        && FileManager.default.destinationOfSymbolicLink(atPath: at("live/back/home/Data/Application/C1/Documents/link").path) == phone.home.path + "/Data")
    check("another password doesn't", fault(made, "wrong horse") == .wrongPassword)
    try BackupFile.write(to: file, head: two, seal: BackupLock.seal(key, two), about: about, secrets: Data("sign-ins".utf8), entries: entries, from: later.copies, isWhole: true) { _ in }
    let other = try Data(contentsOf: file)
    check("two with the same password are never locked alike", made.dropFirst(BackupHead.longest + 5).prefix(200) != other.dropFirst(BackupHead.longest + 5).prefix(200))
    try FileManager.default.removeItem(at: at("live/work/home/Data/Application/C2/a.txt"))
    check("a copy that isn't whole never becomes a backup", (try? BackupFile.write(to: file, head: one, seal: BackupLock.seal(key, one), about: about, secrets: Data(), entries: entries, from: later.copies, isWhole: true) { _ in }) == nil)
    later.forget()
    check("the copies go", !isAt("live/work") && later.left().count == 4)

    // an app that writes all the time while it is copied
    let isWriting = NSLock()
    var isOver = false
    let writer = Thread { while true { isWriting.lock(); let stop = isOver; isWriting.unlock(); if stop { break }; write("live/home/Data/Application/C2/a.txt", UUID().uuidString + String(repeating: "x", count: Int.random(in: 1...9999))) } }
    for number in 0..<400 { write("live/home/Data/Application/C2/Documents/\(number).txt", "\(number)") }
    writer.start()
    Thread.sleep(forTimeInterval: 0.05)
    let outcome = try later.copy("home/Data/Application/C2")
    isWriting.lock(); isOver = true; isWriting.unlock()
    check("an app that is writing is copied another time", outcome == .busy("home/Data/Application/C2/a.txt") && !isAt("live/work/home/Data/Application/C2") && later.left().contains("home/Data/Application/C2"))
    Thread.sleep(forTimeInterval: 0.2)
    check("and once it is quiet it is", try later.copy("home/Data/Application/C2") == .copied && read("live/work/home/Data/Application/C2/Documents/7.txt") == "7")
} catch { check("a backup that makes itself: \(error)", false) }
let then = Date(timeIntervalSince1970: 1_798_000_000), day: TimeInterval = 86400
check("one a week, and the first at once", BackupPlan.isDue(last: nil, failed: nil, now: then) && !BackupPlan.isDue(last: then - 6 * day, failed: nil, now: then) && BackupPlan.isDue(last: then - 7 * day, failed: nil, now: then))
check("after one that didn't work it waits 6 hours", !BackupPlan.isDue(last: nil, failed: then - 3600, now: then) && BackupPlan.isDue(last: nil, failed: then - 7 * 3600, now: then))
check("a clock that was wrong doesn't stop them", BackupPlan.isDue(last: then + 90 * day, failed: then + 90 * day, now: then))
check("no name is used twice", BackupPlan.name("2027-01-03", ending: "x") { _ in false } == "Tandem automatic 2027-01-03.x" && BackupPlan.name("2027-01-03", ending: "x") { !$0.contains("3 3") } == "Tandem automatic 2027-01-03 3.x")
check("the last two stay", BackupPlan.old(["a"]).isEmpty && BackupPlan.old(["a", "b"]).isEmpty && BackupPlan.old(["a", "b", "c"]) == ["a"])
check("only WebKit's half written files are taken away", SiteRules.isCutOff("ContentRuleListHIqVAZ") && !SiteRules.isCutOff("DeclarativeNetRequestContentRuleList.data") && !SiteRules.isCutOff("ContentRuleList") && !SiteRules.isCutOff("ContentRuleList-a.b.c") && !SiteRules.isCutOff("ContentRuleListAbC12.db"))

do {
    // a link in a backup, and a file that wants to go through it
    let evil = at("evil.tandembackup")
    mover.createFile(atPath: evil.path, contents: nil)
    let file = try FileHandle(forWritingTo: evil), writer = try BackupWriter(file, head: lockHead, seal: seal("correct horse", lockHead))
    try writer.add(.about, JSONEncoder().encode(aboutIt))
    try writer.add(.secrets, Data())
    try writer.begin(BackupEntry(kind: .link, path: "home/Tweaks/way", target: playground.path))
    try writer.begin(BackupEntry(kind: .file, path: "home/Tweaks/way/out.txt", size: 1))
    try writer.put(Data([1]))
    try writer.finish()
    try file.close()
    check("nothing is written through a link", fault(try Data(contentsOf: evil)) == .unsafe("home/Tweaks/way/out.txt") && !isAt("out.txt"))
} catch { check("the backup with a link: \(error)", false) }

// MARK: the connection to the phone itself

check("WireGuard on with Wi-Fi: nothing is said", !PhoneLink.isOff([("en0", "192.168.1.9"), ("utun4", "10.7.0.10")]))
check("WireGuard off with Wi-Fi is noticed", PhoneLink.isOff([("lo0", "127.0.0.1"), ("en0", "192.168.1.9")]))
check("another VPN isn't it", PhoneLink.isOff([("en0", "10.7.0.4"), ("utun3", "10.8.0.2")]))
check("without Wi-Fi it isn't asked for", !PhoneLink.isOff([("pdp_ip0", "10.1.2.3")]) && !PhoneLink.isOff([("en2", "169.254.7.7")]))

print("rules checks: \(checks - wrong.count) of \(checks) right -- \(wrong.isEmpty ? "PASS" : "FAIL")")
wrong.forEach { print("  wrong: \($0)") }
exit(wrong.isEmpty ? 0 : 1)
