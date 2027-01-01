// What Tandem's switching code needs from the rest of Tandem, as small as it gets. The stand-in apps count what an app
// must not notice when it is switched away from or back to: touches, and new sizes or safe areas.
import UIKit

enum MultitaskMode: Int { case virtualWindow = 0, nativeWindow = 1, fullScreen = 2 }

enum LCUtils {
    static let appGroupUserDefault = UserDefaults.standard
    static func liveProcessBundleIdentifier() -> String! { "stand-in" }
}

public class LCAppInfo: NSObject {
    let name: String
    init(name: String) { self.name = name }
    func displayName() -> String! { name }
    func iconIsDarkIcon(_ dark: Bool) -> UIImage! { UIImage(systemName: "app.fill") }
}

final class AppInfoProvider {
    static let shared = AppInfoProvider()
    func findAppInfo(appName: String, dataUUID: String) -> LCAppInfo? { LCAppInfo(name: appName) }
}

enum TandemLog {
    static func write(_ message: String) { print("tandem \(message)") }
}

extension String {
    var loc: String {
        ["td.stage.handle": "Switch apps", "td.stage.home": "All apps", "td.stage.reopen": "Tap to open", "td.stage.smallWindow": "Small window"][self] ?? self
    }
}

@MainActor public final class MultitaskDockManager {
    public static let shared = MultitaskDockManager()
    public let windowHostingView: UIView = HostView()
    public var keyWindow: UIWindow? { (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first }

    /// Like VirtualWindowsHostView: touches beside the apps go to what is under it.
    private final class HostView: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? nil : hit
        }
    }
}

public final class AppSceneViewController: UIViewController {
    let content = CountingView()
    var bundleId: String!
    /// Music asks for a light status bar, the others for a dark one.
    var appStatusBar: StageBar { StageBar(bundleId == "Music" ? 1 : 3) }
    public override func loadView() { view = StageContentView() }
    public override func viewDidLoad() {
        super.viewDidLoad()
        content.frame = view.bounds
        content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(content)
    }
    func openURLScheme(_ url: String) {}
    /// Like an app that takes a moment to start.
    private let made = Date()
    var hasDrawn: Bool? { Date().timeIntervalSince(made) > 0.6 }
    private(set) var isSaidHidden = false
    func startedAnew() {}
    let playerNote = "", startNote = ""
    func setHidden(_ isHidden: Bool) { isSaidHidden = isHidden }
    /// Music plays all the time.
    var isPlaying: Bool? { bundleId == "Music" }
    let saysWhenItPlays = true
    var workSoFar: Double? { 1 }
    private(set) var isResting = false
    func setResting(_ rests: Bool) { isResting = rests }
    func terminate() {}
}

/// The inside of a stand-in app.
final class CountingView: UIView {
    var touches = 0
    var layouts = 0
    private var last: (CGSize, UIEdgeInsets)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { self.touches += touches.count }

    override func layoutSubviews() {
        super.layoutSubviews()
        note()
    }

    /// Each new size or safe area is one more time the app would lay itself out.
    func note() {
        guard window != nil, let holder = superview else { return }
        let now = (bounds.size, holder.safeAreaInsets)
        if let last, last == now { return }
        if last != nil { layouts += 1 }
        last = now
    }
}

public final class DecoratedAppSceneViewController: UIViewController {
    let appSceneVC: AppSceneViewController! = AppSceneViewController()
    let name: String
    init(name: String, color: UIColor) {
        self.name = name
        super.init(nibName: nil, bundle: nil)
        appSceneVC.bundleId = name
        view.backgroundColor = color
        view.layer.masksToBounds = true
        addChild(appSceneVC)
        appSceneVC.view.frame = view.bounds
        appSceneVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(appSceneVC.view)
        let label = UILabel()
        label.text = name
        label.font = .systemFont(ofSize: 44, weight: .bold)
        label.textColor = .white
        label.frame = appSceneVC.content.bounds
        label.textAlignment = .center
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        appSceneVC.content.addSubview(label)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Asked to close: the process ends a moment later, as it does on the phone.
    func closeWindow() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { Home.shared?.ended(self) }
    }
}
