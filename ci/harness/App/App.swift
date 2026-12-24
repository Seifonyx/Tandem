import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        ["TDHandleFraction", "TDHandleOnRight"].forEach { UserDefaults.standard.removeObject(forKey: $0) }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = Home()
        window.makeKeyAndVisible()
        self.window = window
    }
}

/// Stands in for Tandem's own screen: opens the stand-in apps and says how they are doing.
final class Home: UIViewController {
    static weak var shared: Home?
    private let names: [(String, UIColor)] = [("Music", .systemIndigo), ("Browser", .systemTeal), ("Notes", .brown)]
    private var open: [String: DecoratedAppSceneViewController] = [:]
    private var homeTouches = 0
    private let state = UILabel()

    override func viewDidLoad() {
        super.viewDidLoad()
        Home.shared = self
        view.backgroundColor = .black
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (name, color) in names {
            stack.addArrangedSubview(button("Open \(name)") { [weak self] in self?.start(name, color) })
            stack.addArrangedSubview(button("Stop \(name)") { [weak self] in
                guard let self, let app = self.open[name] else { return }
                self.ended(app)
            })
        }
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
            let fills = !view.isHidden && view.alpha == 1 && view.transform.isIdentity && view.frame == host.bounds
            parts.append("\(name):\(view.isHidden ? "hidden" : fills ? "shown" : "moving"),touches \(content.touches),layouts \(content.layouts)")
        }
        parts.append("home \(homeTouches)")
        let text = parts.joined(separator: ";")
        if state.text != text { state.text = text }
    }
}
