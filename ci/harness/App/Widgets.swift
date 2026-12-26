// The widgets in ci/harness: how faces look (-widgets), and what the helper in an app writes down (-feed).
import MediaPlayer
import SwiftUI
import UserNotifications

/// Faces as the widget draws them, from the real rules.
struct WidgetGallery: View {
    @State private var pressed = "nothing"

    private let app = WidgetApp(id: "Player.app", name: "Player", bundleID: "x.player", container: "c", version: "1")
    private let now = Date()

    private func face(_ feed: WidgetFeed?, card: WidgetCard? = nil, hasPiece: Bool = false) -> WidgetFace {
        WidgetRules.face(app, feed, card: card, content: .automatic, hasPiece: hasPiece, now: now)
    }

    private var song: WidgetFeed {
        let time = now.timeIntervalSince1970
        return WidgetFeed(time: time, song: .init(title: "A Rather Long Song Title", artist: "Someone", duration: 200, elapsed: 60, at: time, isPlaying: true), cover: "1")
    }

    private static func picture(_ color: UIColor, _ size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            context.cgContext.fillEllipse(in: CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.3, dy: size.height * 0.3))
        }
    }

    private func widget(_ face: WidgetFace, _ size: WidgetFaceView.Size) -> some View {
        let cover = Self.picture(.systemOrange, CGSize(width: 300, height: 300)), piece = Self.picture(.systemTeal, CGSize(width: 600, height: 280))
        return WidgetFaceView(face: face, size: size, icon: Self.picture(.systemIndigo, CGSize(width: 120, height: 120)), cover: cover, piece: piece) { item, label in
            AnyView(Button { pressed = item.title } label: { label }.buttonStyle(.plain))
        }
        .padding(16)
        .frame(width: size == .small ? 158 : 338, height: size == .large ? 354 : 158)
        .background { WidgetBackdrop(face: face, cover: cover, piece: piece) }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    var body: some View {
        let shortcuts = [WidgetFeed.Shortcut(type: "a", title: "Search", symbol: "magnifyingglass"), .init(type: "b", title: "New chat", symbol: "square.and.pencil")]
        let alert = WidgetFeed(time: 0, shortcuts: shortcuts, badge: 3, alert: .init(title: "Dinner at 7", body: "Don’t forget the bread", at: now.timeIntervalSince1970 - 60))
        let card = WidgetCard(title: "Ask Player", text: "Start a new chat", icon: "sparkle", color: "#39516f", buttons: [.init(title: "Own button", icon: "star", action: "open")])
        ScrollView {
            VStack(spacing: 12) {
                Text("pressed \(pressed)")
                HStack(spacing: 22) {
                    widget(face(song), .small)
                    widget(face(alert), .small)
                }
                widget(face(song), .medium)
                widget(face(alert), .medium)
                widget(face(nil, card: card), .medium)
                widget(face(nil, hasPiece: true), .medium)
                widget(face(song), .large)
                AppGridView(items: (1...6).map {
                    .init(id: "\($0)", name: "App \($0)", icon: Self.picture(.systemIndigo, CGSize(width: 120, height: 120)), link: URL(string: "about:blank")!)
                }, rows: 2)
                .padding(16)
                .frame(width: 338, height: 158)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
            .padding(.vertical)
        }
        .background(Color(white: 0.9))
        .foregroundStyle(.black)
    }
}

/// Plays the part of an app: it says what it plays, adds a shortcut and an alert, and is asked to do things.
final class FeedScreen: UIViewController {
    static var shortcut = ""
    private let state = UILabel()
    private var presses: [String] = []
    private var isPlaying = true
    private var starts: [Bool] = []
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feed", isDirectory: true)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGreen
        state.numberOfLines = 0
        state.accessibilityIdentifier = "feed"
        state.frame = CGRect(x: 20, y: 80, width: 340, height: 300)
        view.addSubview(state)
        let command = UIButton(type: .system, primaryAction: UIAction(title: "Press next") { [weak self] _ in self?.tell("next") })
        let pause = UIButton(type: .system, primaryAction: UIAction(title: "Press pause") { [weak self] _ in self?.tell("toggle") })
        let shortcut = UIButton(type: .system, primaryAction: UIAction(title: "Use shortcut") { [weak self] _ in self?.tell("shortcut:search") })
        let locked = UIButton(type: .system, primaryAction: UIAction(title: "Lock it") { [weak self] _ in
            guard let self else { return }
            try? FileManager.default.removeItem(at: self.folder)
        })
        for (index, button) in [command, pause, shortcut, locked].enumerated() {
            button.frame = CGRect(x: 20, y: 400 + index * 50, width: 200, height: 44)
            view.addSubview(button)
        }

        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        write(WidgetApp(id: "Feed.app", name: "Feed", bundleID: "x.feed", container: "me", version: "1"), WidgetPlace.app)
        write(["x": 0.0, "y": 0.5, "width": 1.0, "height": 0.25], WidgetPlace.part)
        // the first start, one after it closed at once, and the one after that
        starts = [TDWidgetFeedMayStart(folder.path), TDWidgetFeedMayStart(folder.path), TDWidgetFeedMayStart(folder.path)]
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("problem.txt"))
        TDWidgetFeedStart(folder.path, "me", true)

        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.addTarget { [weak self] _ in
            self?.presses.append("next")
            return .success
        }
        center.pauseCommand.addTarget(self, action: #selector(pauseIt))
        say()
        UIApplication.shared.shortcutItems = [UIApplicationShortcutItem(type: "search", localizedTitle: "Search")]
        let content = UNMutableNotificationContent()
        content.title = "Hello"
        content.body = "There"
        content.badge = 4
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "a", content: content, trigger: nil))
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in self?.show() }
    }

    private func say() {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 600)).image { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 600, height: 600)) }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Song", MPMediaItemPropertyArtist: "Artist", MPMediaItemPropertyAlbumTitle: "Album",
            MPMediaItemPropertyPlaybackDuration: 100.0, MPNowPlayingInfoPropertyElapsedPlaybackTime: 10.0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPMediaItemPropertyArtwork: MPMediaItemArtwork(boundsSize: image.size) { _ in image },
        ]
    }

    @objc private func pauseIt(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        presses.append("pause")
        isPlaying = false
        say()
        return .success
    }

    private func write(_ value: some Encodable, _ name: String) {
        try? JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
    }

    private func tell(_ what: String) {
        write(WidgetOrder(what: what, at: Date().timeIntervalSince1970), WidgetPlace.order)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(WidgetPlace.command as CFString), nil, nil, true)
    }

    private func show() {
        let feed = WidgetPlace.read(WidgetFeed.self, folder.appendingPathComponent(WidgetPlace.feed))
        let song = feed?.song
        let cover = UIImage(contentsOfFile: folder.appendingPathComponent(WidgetPlace.cover).path)
        let piece = UIImage(contentsOfFile: folder.appendingPathComponent(WidgetPlace.piece).path)
        state.text = [
            "song \(song?.title ?? "-"), \(song?.artist ?? "-"), \(song?.album ?? "-"), \(Int(song?.duration ?? 0)), \(song?.isPlaying == true ? "plays" : "stands")",
            "cover \(Int(cover?.size.width ?? 0))",
            "shortcuts \((feed?.shortcuts ?? []).map(\.title).joined(separator: ","))",
            "alert \(feed?.alert?.title ?? "-"), \(feed?.alert?.body ?? "-"), badge \(feed?.badge ?? 0)",
            "piece \(piece == nil ? "no" : "yes")",
            "pressed \(presses.joined(separator: ",")) \(Self.shortcut)",
            "problem \((try? String(contentsOf: folder.appendingPathComponent("problem.txt"), encoding: .utf8)) ?? "none")",
            "starts \(starts.map { $0 ? "yes" : "no" }.joined(separator: ",")), mark \(FileManager.default.fileExists(atPath: folder.appendingPathComponent("starting").path))",
            "folder \(FileManager.default.fileExists(atPath: folder.path) ? "there" : "gone")",
        ].joined(separator: "\n")
    }
}
