import SwiftUI
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate, ObservableObject {
    var window: UIWindow?

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        FeedScreen.shortcut = shortcutItem.type
        completionHandler(true)
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        if !CommandLine.arguments.contains("-keep") {
            ["TDHandleFraction", "TDHandleOnRight", "TDOpenApps", "TDOnScreen"].forEach { UserDefaults.standard.removeObject(forKey: $0) }
        }
        let window = UIWindow(windowScene: scene)
        let isList = CommandLine.arguments.contains("-apps")
        let isOther = isList || CommandLine.arguments.contains("-widgets") || CommandLine.arguments.contains("-feed")
        window.rootViewController = !isOther ? Home() : isList ? UIHostingController(rootView: AppListScreen()) : CommandLine.arguments.contains("-feed") ? FeedScreen() : UIHostingController(rootView: WidgetGallery())
        window.makeKeyAndVisible()
        self.window = window
        if isOther { return }
        StageManager.registerDefaults()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { StageManager.shared.restore() }
    }
}

/// Stands in for Tandem's own screen: opens the stand-in apps and says how they are doing.
final class Home: UIViewController {
    static weak var shared: Home?
    private let names: [(String, UIColor)] = [("Music", .systemIndigo), ("Browser", .systemTeal), ("Notes", .brown)]
    private var open: [String: DecoratedAppSceneViewController] = [:]
    private var homeTouches = 0
    /// How often each was opened, and those that iOS closes (Lose), now or while Tandem is away.
    private var opens: [String: Int] = [:]
    private var quit: Set<String> = []
    /// Those that had their card over them while they started.
    private var covered: Set<String> = []
    private var lostWhenAway: String?
    private var isCoveredLater = false
    private var floating: DecoratedAppSceneViewController?
    private let state = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        Home.shared = self
        view.backgroundColor = .black
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (name, color) in names {
            stack.addArrangedSubview(button("Open \(name)") { [weak self] in self?.start(name, color) })
            stack.addArrangedSubview(button("Stop \(name)") { [weak self] in
                guard let self, let app = self.open[name] else { return }
                self.quit.insert(name)
                self.ended(app)
            })
            stack.addArrangedSubview(button("Lose \(name)") { [weak self] in
                guard let self, let app = self.open[name] else { return }
                self.ended(app)
            })
            stack.addArrangedSubview(button("Lose \(name) when away") { [weak self] in self?.lostWhenAway = name })
        }
        // something of iOS that comes over everything a moment after Browser was opened
        stack.addArrangedSubview(button("Cover later") { [weak self] in
            self?.isCoveredLater = true
        })
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -60),
        ])
        let host = MultitaskDockManager.shared.windowHostingView
        host.frame = view.bounds
        host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host)
        state.accessibilityIdentifier = "state"
        state.font = .systemFont(ofSize: 1)
        state.frame = CGRect(x: 0, y: 0, width: 2, height: 2)
        view.addSubview(state)
        StageManager.shared.reopening = StageReopening(
            remembers: { [weak self] in self?.quit.contains($0) == false },
            open: { [weak self] name, _ in
                guard let self, let color = self.names.first(where: { $0.0 == name })?.1 else { return false }
                self.start(name, color)
                return true
            },
            lastSeen: { _ in nil })
        // iOS takes a moment to start and end the small window
        StageManager.shared.smallWindow = StageSmallWindow(
            start: { [weak self] app in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self?.floating = app
                    StageManager.shared.floatStarted(app)
                }
            },
            stop: { [weak self] restore in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard let app = self?.floating else { return }
                    self?.floating = nil
                    StageManager.shared.floatEnded(app, restore: restore)
                }
            })
        NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let name = self.lostWhenAway, let app = self.open[name] else { return }
                self.lostWhenAway = nil
                self.ended(app)
            }
        }
        CADisplayLink(target: self, selector: #selector(tick)).add(to: .main, forMode: .common)
    }

    private func button(_ title: String, _ action: @escaping () -> Void) -> UIButton {
        var configuration = UIButton.Configuration.gray()
        configuration.title = title
        return UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.homeTouches += 1
            action()
        })
    }

    private func start(_ name: String, _ color: UIColor) {
        if StageManager.shared.show(uuid: name) { return }
        let app = DecoratedAppSceneViewController(name: name, color: color)
        MultitaskDockManager.shared.windowHostingView.addSubview(app.view)
        addChild(app)
        open[name] = app
        opens[name, default: 0] += 1
        if isCoveredLater, name == "Browser" {
            isCoveredLater = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let window = self?.view.window else { return }
                window.addSubview(UIView(frame: window.bounds))
            }
        }
        quit.remove(name)
        StageManager.shared.add(app, name: name, uuid: name)
    }

    func ended(_ app: DecoratedAppSceneViewController) {
        open[app.name] = nil
        StageManager.shared.appExited(uuid: app.name, view: app.view)
        app.removeFromParent()
    }

    /// "Music:shown,touches 0,layouts 0;Browser:…;home 2", every frame.
    @objc private func tick() {
        let host = MultitaskDockManager.shared.windowHostingView
        var parts: [String] = []
        for (name, _) in names {
            guard let app = open[name], let view = app.view else { continue }
            let content = app.appSceneVC.content
            content.note()
            let covers = view.subviews.filter { $0 is StageSleeper }.count
            if covers > 0 { covered.insert(name) }
            let fills = !view.isHidden && view.alpha == 1 && view.transform.isIdentity && view.frame == host.bounds
            parts.append("\(name):\(view.isHidden ? "hidden" : fills ? "shown" : "moving"),touches \(content.touches),layouts \(content.layouts),opens \(opens[name] ?? 0),covers \(covers),covered \(covered.contains(name) ? 1 : 0),behind \(app.appSceneVC.isSaidHidden ? 1 : 0),rests \(app.appSceneVC.isResting ? 1 : 0)")
        }
        parts.append("home \(homeTouches)")
        parts.append("bar \(view.window?.windowScene?.statusBarManager?.statusBarStyle.rawValue ?? -1)")
        let text = parts.joined(separator: ";")
        if state.text != text { state.text = text }
    }
}
