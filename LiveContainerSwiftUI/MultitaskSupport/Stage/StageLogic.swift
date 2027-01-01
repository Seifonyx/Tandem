//
//  StageLogic.swift
//  Tandem
//
//  The rules of full screen switching, with no UIKit in them, so ci/tests/main.swift can run them on a Mac.
//

import CoreGraphics
import Foundation

/// Somewhere the screen can be: Tandem's own screen, or one of the open apps.
enum StagePlace: Equatable {
    case home
    case app(String)
}

/// The open apps, most recently used first, and the one on screen.
struct StageOrder {
    private(set) var recents: [String] = []
    /// The app on screen, nil on Tandem's own screen.
    private(set) var current: String?
    /// The app in the small window: still open, but nowhere to go to.
    private(set) var floating: String?

    /// The apps a pull or the switcher can lead to.
    var reachable: [String] { recents.filter { $0 != floating } }

    var place: StagePlace {
        current.map { .app($0) } ?? .home
    }

    /// Where a pull on the handle leads: the app used before this one, or home when this is the only one open. From
    /// home, the app used last. Nil when nothing is open.
    var pullTarget: StagePlace? {
        guard let current else {
            return reachable.first.map { .app($0) }
        }
        return reachable.first { $0 != current }.map { .app($0) } ?? .home
    }

    mutating func open(_ id: String) {
        recents.removeAll { $0 == id }
        recents.insert(id, at: 0)
        current = id
        if floating == id { floating = nil }
    }

    /// An app from last time, behind the ones already open.
    mutating func remember(_ id: String) {
        if !recents.contains(id) { recents.append(id) }
    }

    /// The app on screen goes into the small window, and the one used before it shows.
    mutating func float(_ id: String) {
        guard recents.contains(id) else { return }
        floating = id
        guard current == id else { return }
        current = nil
        if let next = reachable.first { open(next) }
    }

    /// The small window was closed: the app stays open behind the others.
    mutating func land() {
        floating = nil
    }

    mutating func goHome() {
        current = nil
    }

    mutating func go(to place: StagePlace) {
        switch place {
        case .home: goHome()
        case .app(let id): if recents.contains(id) { open(id) }
        }
    }

    /// An app closed or stopped. The others keep playing and keep their order; when it was on screen, home shows.
    mutating func close(_ id: String) {
        recents.removeAll { $0 == id }
        if current == id { current = nil }
        if floating == id { floating = nil }
    }
}

/// How an app wants the clock and battery at the top, as it wrote it down (TDAppState.bar).
struct StageBar: Equatable {
    /// Nil when it can't be told: then it is what fits Tandem.
    var isLight: Bool?
    var isHidden: Bool

    /// Hidden only for an app that surely asks for it.
    init(_ written: UInt32) {
        switch written & 15 {
        case 1: isLight = true
        case 3: isLight = false
        default: isLight = nil
        }
        isHidden = isLight != nil && written & 16 != 0
    }
}

/// How an app was doing when it was last heard of.
struct StageLastSeen {
    var alive: Date
    /// When it was last told that Tandem left the screen.
    var background: Date?
    var isPlaying = false
    /// How many of its files iOS lets it keep locked while it is paused.
    var files = 0
    /// In MB, when it was last alive.
    var memory = 0
}

/// What happens to an app's place after its process ended without being closed here.
enum StageEnd: Equatable {
    /// It goes, as if it had been closed.
    case gone
    /// It keeps its card, and opens again when it is next on screen.
    case asleep

    /// - whileAway: Tandem wasn't on screen when it ended.
    /// - reopenedFor: how long it lasted, when Tandem had opened it again by itself.
    static func of(onScreen: Bool, whileAway: Bool, canReopen: Bool, reopenedFor: TimeInterval?) -> StageEnd {
        guard canReopen else { return .gone }
        // opening it once more would only end the same way
        if let reopenedFor, reopenedFor < 10 { return .gone }
        // in use it quit or crashed, and the person saw it; behind another app or while away iOS took it
        return onScreen && !whileAway ? .gone : .asleep
    }

    /// Whether it ended while Tandem wasn't on screen. Tandem only hears of it on its return, or a moment later.
    static func wasAway(isAway: Bool, returned: Date?, lastAlive: Date?, now: Date) -> Bool {
        if isAway { return true }
        guard let returned else { return false }
        if now.timeIntervalSince(returned) < 3 { return true }
        return lastAlive.map { $0 < returned } ?? false
    }
}

/// An app that is starting.
enum StageStart {
    /// Whether its card can go. Not before it has grown to the whole screen, and never waiting for good.
    /// - hasDrawn: what the app itself says. Nil while it hasn't said anything.
    static func isOver(waited: TimeInterval, hasDrawn: Bool?) -> Bool {
        switch hasDrawn {
        case true?: return waited >= 0.35
        case false?: return waited >= 6
        case nil: return waited >= 3
        }
    }

    /// How long to wait before an app is opened again: its last process has to let go of its files first.
    /// - ended: when that process ended. Nil when Tandem itself ended with it.
    static func wait(ended: Date?, lastAlive: Date?, now: Date) -> TimeInterval {
        if let ended { return min(0.5, max(0, 0.5 - now.timeIntervalSince(ended))) }
        // it says every 3 seconds that it is there
        if let lastAlive, now.timeIntervalSince(lastAlive) > 4 { return 0 }
        return 0.5
    }
}

/// An app the person lets rest while another one is on screen: iOS then treats it like any app that was left, and it stops working.
enum StageRest {
    /// The apps that may, by the names of their folders.
    static let key = "TDRestingApps"
    /// Going back and forth between two apps never puts one to rest.
    static let patience: TimeInterval = 30

    /// What makes a sound goes on, always. When it can't be told who does, nobody rests.
    /// - isPlaying: what the app says itself. Nil while it hasn't said anything.
    /// - says: whether it would say so. A website doesn't.
    static func begins(hiddenFor: TimeInterval, patience: TimeInterval, isPlaying: Bool?, says: Bool, isSound: Bool, isSoundKnown: Bool) -> Bool {
        guard hiddenFor >= patience, isPlaying == false else { return false }
        return !isSound || (says && isSoundKnown)
    }

    /// Whether an app may end for its update while Tandem is away. Only what iOS could do to it at any moment as well: it keeps its card and opens again.
    static func mayEnd(awayFor: TimeInterval, isPlaying: Bool?, says: Bool, canReopen: Bool) -> Bool {
        awayFor >= 3600 && isPlaying == false && says && canReopen
    }
}

/// The pull from the handle. Distances and speeds are positive away from the handle's edge, into the screen.
enum StagePull {
    /// Whether letting go here switches. A quick flick is enough; pulling back towards the edge always cancels.
    static func switches(distance: CGFloat, velocity: CGFloat, width: CGFloat) -> Bool {
        guard width > 0, distance > 8 else { return false }
        if velocity < -200 { return false }
        return distance + max(velocity, 0) * 0.18 > width * 0.35
    }

    static func progress(distance: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        return min(1, max(0, distance / width))
    }
}

/// Where the cards of the open apps are in the switcher. Card 0 is the app that was on screen.
struct StageCards {
    var size: CGSize
    var count: Int

    static let spacing: CGFloat = 18

    var scale: CGFloat { size.width > size.height ? 0.56 : 0.66 }
    var step: CGFloat { size.width * scale + Self.spacing }

    /// How far a card is from the middle of the screen when the switcher is scrolled to `scroll` (in cards).
    func offset(of index: Int, scroll: CGFloat) -> CGFloat {
        (CGFloat(index) - scroll) * step
    }

    /// The scroll position for a drag, with resistance past the first and last card.
    func scroll(from start: CGFloat, translation: CGFloat) -> CGFloat {
        let wanted = start - translation / step
        let last = CGFloat(max(0, count - 1))
        if wanted < 0 { return wanted * 0.3 }
        if wanted > last { return last + (wanted - last) * 0.3 }
        return wanted
    }

    /// The card the switcher comes to rest on after a drag.
    func resting(scroll: CGFloat, velocity: CGFloat) -> Int {
        let projected = scroll - velocity * 0.15 / step
        return min(max(0, count - 1), max(0, Int(projected.rounded())))
    }

    /// The card under a point, measured from the middle of the screen.
    func card(at x: CGFloat, scroll: CGFloat) -> Int? {
        let half = size.width * scale / 2
        return (0..<max(0, count)).first { abs(offset(of: $0, scroll: scroll) - x) <= half }
    }
}

/// Where the handle sits: a side of the screen, and how far down as a fraction, so it survives rotation.
struct StageHandlePosition: Equatable {
    var onRight = true
    var fraction: CGFloat = 0.6

    static func at(_ point: CGPoint, in size: CGSize) -> StageHandlePosition {
        guard size.width > 0, size.height > 0 else { return StageHandlePosition() }
        return StageHandlePosition(onRight: point.x >= size.width / 2, fraction: min(0.85, max(0.15, point.y / size.height)))
    }

    func center(in size: CGSize, handleWidth: CGFloat) -> CGPoint {
        let y = min(0.85, max(0.15, fraction)) * size.height
        return CGPoint(x: onRight ? size.width - handleWidth / 2 : handleWidth / 2, y: y)
    }
}
