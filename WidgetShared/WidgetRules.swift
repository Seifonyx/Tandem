//
//  WidgetRules.swift
//  Tandem
//
//  What a widget shows for an app. Shared by Tandem, its widget and ci/tests, so Foundation only.
//
//  The app's helper (TweakLoader/TDWidgetFeed.m) writes down what the app tells iOS anyway: a WidgetFeed. From that comes
//  a WidgetFace, which WidgetFaceView draws. An app can also have a card of its own, a WidgetCard: a small JSON file that
//  says what goes where. It comes before anything automatic.
//

import Foundation

/// Where the widget, Tandem and the apps leave things for each other: a folder per app in the shared container.
enum WidgetPlace {
    static let kind = "TandemApp", allKind = "TandemApps"
    /// Said by an app that wrote something new, and to the apps when there is a command for one.
    static let changed = "io.github.seifonyx.tandem.widgets"
    static let command = "io.github.seifonyx.tandem.widgets.command"

    static let app = "app.json", feed = "feed.json", card = "card.json", order = "command.json", part = "piece.json"
    static let icon = "icon.png", cover = "cover.jpg", piece = "piece.jpg", screen = "screen.jpg"

    static func folder(in group: URL) -> URL { group.appendingPathComponent("Tandem/Widgets", isDirectory: true) }

    /// The folder of one app. Nil for a name that would lead anywhere else.
    static func folder(of id: String, in all: URL) -> URL? {
        guard !id.isEmpty, id != ".", id != "..", !id.contains("/") else { return nil }
        return all.appendingPathComponent(id, isDirectory: true)
    }

    static func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    static func apps(in all: URL) -> [WidgetApp] {
        ((try? FileManager.default.contentsOfDirectory(atPath: all.path)) ?? [])
            .compactMap { folder(of: $0, in: all).flatMap { read(WidgetApp.self, $0.appendingPathComponent(app)) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// An app that may be in a widget. Written by Tandem; a locked or hidden app has none.
struct WidgetApp: Codable, Equatable {
    /// The name of its folder in Tandem. It stays the same when the app is updated.
    var id: String
    var name: String
    var bundleID: String
    var container: String?
    var version: String
}

/// What an app last said about itself.
struct WidgetFeed: Codable, Equatable {
    struct Song: Codable, Equatable {
        var title: String
        var artist: String?
        var album: String?
        var duration: Double?
        /// How far it was, and when that was.
        var elapsed: Double?
        var at: Double
        var isPlaying: Bool
    }
    struct Shortcut: Codable, Equatable {
        var type: String
        var title: String
        var symbol: String?
    }
    struct Alert: Codable, Equatable {
        var title: String
        var body: String?
        var at: Double
    }

    /// Renewed every minute while it plays: an app that iOS closed doesn't go on playing in the widget.
    var time: Double
    var song: Song?
    var cover: String?
    var shortcuts: [Shortcut]?
    var badge: Int?
    var alert: Alert?
}

/// What a button or a tap does.
enum WidgetAction: Equatable {
    case open
    /// play, toggle, next, previous, or shortcut:<its type>
    case tell(String)
    case url(String)

    init(_ text: String) {
        if text.hasPrefix("url:") {
            self = .url(String(text.dropFirst(4)))
        } else if text.hasPrefix("shortcut:") || ["play", "toggle", "next", "previous"].contains(text) {
            self = .tell(text)
        } else {
            self = .open
        }
    }

    /// Opens the app and then does it.
    func link(_ app: WidgetApp) -> URL {
        var parts = URLComponents()
        parts.scheme = "livecontainer"
        parts.host = "livecontainer-launch"
        var items = [URLQueryItem(name: "bundle-name", value: app.id)]
        if let container = app.container { items.append(URLQueryItem(name: "container-folder-name", value: container)) }
        switch self {
        case .open: break
        case .tell(let what): items.append(URLQueryItem(name: "td-do", value: Data(what.utf8).base64EncodedString()))
        case .url(let url): items.append(URLQueryItem(name: "open-url", value: Data(url.utf8).base64EncodedString()))
        }
        parts.queryItems = items
        return parts.url!
    }
}

/// A command for an app, in its folder until the app has read it.
struct WidgetOrder: Codable {
    var what: String
    var at: Double
}

/// An app's own card, from a JSON file. Everything may be left out. Texts can hold {song}, {artist}, {album}, {badge},
/// {alert}, {alertText} and {app}; {song|Nothing playing} says what to show without one. A text missing its value goes.
struct WidgetCard: Codable, Equatable {
    struct Button: Codable, Equatable {
        var title: String
        /// An SF Symbol.
        var icon: String?
        var action: String
    }
    var title: String?
    var text: String?
    var note: String?
    var icon: String?
    /// #rrggbb
    var color: String?
    var cover: Bool?
    var piece: Bool?
    var progress: Bool?
    var controls: Bool?
    var buttons: [Button]?
    var tap: String?
}

/// What the person wants to see of the app.
enum WidgetContent: String, CaseIterable {
    case automatic, song, alerts, piece, shortcuts
}

/// What is drawn.
struct WidgetFace: Equatable {
    enum Picture: Equatable { case none, cover, piece }
    struct Button: Equatable {
        var title: String
        var symbol: String
        var action: WidgetAction
        /// Done by the app where it is. The others open it.
        var staysHere = false
    }
    var title: String
    var text: String?
    var note: String?
    var symbol: String?
    var color: String?
    var picture = Picture.none
    var progress: ClosedRange<Date>?
    /// Previous, play or pause, next.
    var controls: [Button] = []
    var buttons: [Button] = []
    var badge = 0
    var tap = WidgetAction.open
}

enum WidgetRules {
    /// The apps in the widget of all apps: the chosen ones in the order they were chosen, or every one, as far as they fit.
    static func shown(_ apps: [WidgetApp], chosen: [String], places: Int) -> [WidgetApp] {
        let picked = chosen.compactMap { id in apps.first { $0.id == id } }
        return Array((chosen.isEmpty ? apps : picked).prefix(places))
    }

    /// - card: the app's own card, if it has one.
    /// - hasPiece: a part of its screen was chosen, and there is a picture of it.
    static func face(_ app: WidgetApp, _ feed: WidgetFeed?, card: WidgetCard?, content: WidgetContent, hasPiece: Bool, now: Date) -> WidgetFace {
        let isPlaying = Self.isPlaying(feed, now)
        if content == .automatic, let card, let face = own(card, app, feed, hasPiece: hasPiece, isPlaying: isPlaying, now: now) { return face }

        var face = WidgetFace(title: app.name)
        face.badge = feed?.badge ?? 0
        let shortcuts = (feed?.shortcuts ?? []).map {
            WidgetFace.Button(title: $0.title, symbol: $0.symbol ?? "arrow.up.forward.app", action: .tell("shortcut:" + $0.type))
        }
        let alert = feed?.alert.flatMap { isFresh($0, now) ? $0 : nil }
        switch content == .automatic ? choose(feed, alert, hasPiece: hasPiece, isPlaying: isPlaying) : content {
        case .piece where hasPiece:
            face.picture = .piece
        case .song:
            guard let song = feed?.song else {
                face.text = "Nothing playing"
                return face
            }
            face.title = song.title
            face.text = song.artist ?? song.album
            face.picture = feed?.cover == nil ? .none : .cover
            face.controls = controls(isPlaying)
            face.progress = isPlaying ? progress(song) : nil
        case .alerts where alert != nil:
            face.title = alert!.title
            face.text = alert!.body
            face.note = app.name
            face.buttons = shortcuts
        case .alerts:
            face.text = face.badge > 0 ? "\(face.badge) unread" : "Nothing new"
        default:
            face.buttons = shortcuts
            if face.badge > 0 { face.text = "\(face.badge) unread" }
        }
        return face
    }

    /// What plays now, the part of the screen someone chose, what is new, what played last, and else its shortcuts.
    private static func choose(_ feed: WidgetFeed?, _ alert: WidgetFeed.Alert?, hasPiece: Bool, isPlaying: Bool) -> WidgetContent {
        if isPlaying { return .song }
        if hasPiece { return .piece }
        if alert != nil { return .alerts }
        return feed?.song != nil ? .song : .shortcuts
    }

    static func isPlaying(_ feed: WidgetFeed?, _ now: Date) -> Bool {
        guard let feed, let song = feed.song, song.isPlaying else { return false }
        return now.timeIntervalSince1970 - feed.time < 180
    }

    private static func isFresh(_ alert: WidgetFeed.Alert, _ now: Date) -> Bool {
        let age = now.timeIntervalSince1970 - alert.at
        return age >= 0 && age < 12 * 3600
    }

    private static func progress(_ song: WidgetFeed.Song) -> ClosedRange<Date>? {
        guard let duration = song.duration, duration > 1, duration < 24 * 3600 else { return nil }
        let start = Date(timeIntervalSince1970: song.at - min(max(song.elapsed ?? 0, 0), duration))
        return start...start.addingTimeInterval(duration)
    }

    /// Play opens the app when it isn't playing: by then iOS has usually paused it, and it couldn't hear anything.
    private static func controls(_ isPlaying: Bool) -> [WidgetFace.Button] {
        guard isPlaying else { return [.init(title: "Play", symbol: "play.fill", action: .tell("play"))] }
        return [.init(title: "Previous", symbol: "backward.fill", action: .tell("previous"), staysHere: true),
                .init(title: "Pause", symbol: "pause.fill", action: .tell("toggle"), staysHere: true),
                .init(title: "Next", symbol: "forward.fill", action: .tell("next"), staysHere: true)]
    }

    /// When the widget should look again: when the song is over, and otherwise now and then. iOS has the last word.
    static func nextLook(_ feed: WidgetFeed?, now: Date) -> Date {
        if isPlaying(feed, now), let song = feed?.song, let end = progress(song)?.upperBound, end > now {
            return min(max(end.addingTimeInterval(3), now.addingTimeInterval(60)), now.addingTimeInterval(900))
        }
        let later = now.addingTimeInterval(1800)
        // an alert that is still to come
        if let at = feed?.alert?.at, at > now.timeIntervalSince1970 { return min(Date(timeIntervalSince1970: at + 1), later) }
        return later
    }

    // MARK: an app's own card

    private static func own(_ card: WidgetCard, _ app: WidgetApp, _ feed: WidgetFeed?, hasPiece: Bool, isPlaying: Bool, now: Date) -> WidgetFace? {
        var values = ["app": app.name]
        values["song"] = feed?.song?.title
        values["artist"] = feed?.song?.artist
        values["album"] = feed?.song?.album
        values["badge"] = feed?.badge.flatMap { $0 > 0 ? String($0) : nil }
        if let alert = feed?.alert, isFresh(alert, now) {
            values["alert"] = alert.title
            values["alertText"] = alert.body
        }
        let title = card.title.flatMap { fill($0, values) }
        // it has nothing to say now: then what is automatic is better than an empty card
        if title == nil, card.title != nil { return nil }
        var face = WidgetFace(title: title ?? app.name)
        face.text = card.text.flatMap { fill($0, values) }
        face.note = card.note.flatMap { fill($0, values) }
        face.symbol = card.icon
        face.color = card.color
        face.picture = card.piece == true && hasPiece ? .piece : card.cover == true && feed?.cover != nil ? .cover : .none
        if card.progress == true, isPlaying { face.progress = feed?.song.flatMap(progress) }
        if card.controls == true, feed?.song != nil { face.controls = controls(isPlaying) }
        face.buttons = (card.buttons ?? []).map { button -> WidgetFace.Button in
            let action = WidgetAction(button.action)
            return WidgetFace.Button(title: button.title, symbol: button.icon ?? "arrow.up.forward.app", action: action,
                         staysHere: isPlaying && ["toggle", "next", "previous"].contains(button.action))
        }
        face.tap = card.tap.map(WidgetAction.init) ?? .open
        return face
    }

    /// Nil when a value is missing and nothing is said to take its place.
    static func fill(_ text: String, _ values: [String: String]) -> String? {
        var result = "", rest = Substring(text)
        while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
            result += rest[..<open]
            let inside = rest[rest.index(after: open)..<close].split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard let value = values[String(inside[0])] ?? (inside.count > 1 ? String(inside[1]) : nil) else { return nil }
            result += value
            rest = rest[rest.index(after: close)...]
        }
        return result + rest
    }
}
