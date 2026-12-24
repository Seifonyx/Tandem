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

    var place: StagePlace {
        current.map { .app($0) } ?? .home
    }

    /// Where a pull on the handle leads: the app used before this one, or home when this is the only one open. From
    /// home, the app used last. Nil when nothing is open.
    var pullTarget: StagePlace? {
        guard let current else {
            return recents.first.map { .app($0) }
        }
        return recents.first { $0 != current }.map { .app($0) } ?? .home
    }

    mutating func open(_ id: String) {
        recents.removeAll { $0 == id }
        recents.insert(id, at: 0)
        current = id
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
