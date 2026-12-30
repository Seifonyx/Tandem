
// MARK: - Tandem

/// Shows how far the installing of an app is, over whatever the updater shows. Tandem itself is closed by iOS at the last step: then a
/// notification goes on, and what is written down here lets Tandem and its widget say how it ended (WidgetShared/OwnInstall.swift).
/// Added by ci/updater/changes.py.
@MainActor
final class TandemProgress
{
    enum Part: Int { case reading = 1, asking, signing, sending, installing }

    private static var latest: TandemProgress?
    private static let panel = TandemPanel()
    private static let notifications = ["td.install", "td.install.check"]
    private static let file = "TandemUpdater/installing.json"

    private let context: InstallAppOperationContext
    private let isTandem: Bool
    private var name: String
    private var part = Part.reading
    private var isWritten = false

    init(_ operation: AppOperation, _ context: InstallAppOperationContext)
    {
        self.context = context
        self.isTandem = operation.bundleIdentifier.isAltStoreAppID || (operation.app as? ALTApplication)?.isAltStoreApp == true
        self.name = self.isTandem ? "Tandem" : operation.app.name
        Self.latest = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        self.show()
    }

    func at(_ step: PipelineStep) async
    {
        let next: Part?
        switch step
        {
        case .downloadApp, .verifyApp, .cacheApp, .stageApp: next = .reading
        case .verifyCertificate, .fetchProvisioningProfiles: next = .asking
        case .changeAppIcon, .resignApp, .exportResignedIPA, .createIPA: next = .signing
        case .sendApp: next = .sending
        case .installApp: next = .installing
        default: next = nil
        }
        guard let next, next.rawValue >= self.part.rawValue else { return }
        if next != self.part { debugLog("[Tandem] progress: \(self.name), step \(next.rawValue) of 5") }
        self.part = next
        Self.latest = self
        self.show()
        guard next == .installing, self.isTandem else { return }
        self.writeDown()
        // iOS closes Tandem in a moment: long enough to read why
        try? await Task.sleep(nanoseconds: 3_000_000_000)
    }

    /// A newer Tandem is on its way from the internet. Nil: it isn't any more.
    static func loads(_ version: String?)
    {
        guard self.latest == nil else { return }
        guard let version else { return self.panel.hide() }
        self.panel.show(String(format: NSLocalizedString("Installing %@", comment: ""), "Tandem \(version)"), NSLocalizedString("Loading it from the internet", comment: ""), 0.05)
    }

    /// While the person has to switch on Airplane Mode.
    static func waits(_ isWaiting: Bool)
    {
        guard let latest, latest.part == .sending else { return }
        if isWaiting { self.panel.show(latest.title, NSLocalizedString("Step 4 of 5: waiting for Airplane Mode", comment: ""), 0.6) } else { latest.show() }
    }

    func end(isDone: Bool)
    {
        debugLog("[Tandem] progress: \(self.name) \(isDone ? "is installed" : "wasn't installed")")
        if self.isWritten { Self.take(self.group) }
        let text = isDone ? String(format: NSLocalizedString("%@ is installed", comment: ""), self.name)
                          : String(format: NSLocalizedString("%@ wasn't installed", comment: ""), self.name)
        let more = isDone ? NSLocalizedString("Everything is ready.", comment: "") : NSLocalizedString("Everything stays as it was. You can try again.", comment: "")
        if UIApplication.shared.applicationState != .active { Self.tell(Self.notifications[0], text, more, after: 1) }
        guard Self.latest === self else { return }
        Self.latest = nil
        Self.panel.show(text, more, isDone ? 1 : 0, isEnd: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if Self.latest == nil { Self.panel.hide() } }
    }

    // MARK: what it says

    private var version: String?
    {
        (self.context.resignedAppBundle ?? self.context.targetAppBundle)?.infoPlist["CFBundleShortVersionString"] as? String
    }

    private var title: String
    {
        String(format: NSLocalizedString("Installing %@", comment: ""), [self.name, self.version].compactMap { $0 }.joined(separator: " "))
    }

    private func show()
    {
        let text: String
        switch self.part
        {
        case .reading: text = NSLocalizedString("reading the app", comment: "")
        case .asking: text = NSLocalizedString("asking Apple", comment: "")
        case .signing: text = NSLocalizedString("signing it", comment: "")
        case .sending: text = NSLocalizedString("copying it to the iPhone", comment: "")
        case .installing: text = self.isTandem ? NSLocalizedString("Tandem closes now. You get a message when it can be opened again.", comment: "")
                                               : NSLocalizedString("iOS installs it", comment: "")
        }
        Self.panel.show(self.title, String(format: NSLocalizedString("Step %d of 5: %@", comment: ""), self.part.rawValue, text), Float(self.part.rawValue) / 5 - 0.1)
    }

    // MARK: Tandem itself

    private var group: URL?
    {
        Bundle.main.altstoreAppGroup.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }

    private func writeDown()
    {
        self.isWritten = true
        let version = self.version ?? "?"
        // Bundle.main is the updater here: Tandem's own is LiveContainer's to give
        let place = NSSelectorFromString("lcMainBundle"), type = UserDefaults.self as AnyObject
        if type.responds(to: place), let own = type.perform(place)?.takeUnretainedValue() as? Bundle, let group = self.group
        {
            let parts = own.bundlePath.split(separator: "/").map(String.init)
            if let app = parts.firstIndex(where: { $0.hasSuffix(".app") }), app > 0
            {
                let began: [String: Any] = ["version": version, "place": parts[app - 1], "at": Date().timeIntervalSince1970]
                do { try JSONSerialization.data(withJSONObject: began).write(to: group.appendingPathComponent(Self.file), options: .atomic) }
                catch { debugLog("[Tandem] progress: can't write down that it began: \(error)") }
            }
        }
        debugLog("[Tandem] progress: iOS replaces Tandem with \(version) now")
        let airplane = TandemNetwork.isOnline ? "" : " " + NSLocalizedString("Airplane Mode can go off then.", comment: "")
        Self.tell(Self.notifications[0], String(format: NSLocalizedString("Installing Tandem %@", comment: ""), version),
                  NSLocalizedString("Please don't open it yet. It takes less than a minute.", comment: ""), after: 4)
        Self.tell(Self.notifications[1], NSLocalizedString("Tandem should be ready", comment: ""),
                  NSLocalizedString("Tap to see whether the update worked.", comment: "") + airplane, after: 60)
    }

    private static func take(_ group: URL?)
    {
        if let group { try? FileManager.default.removeItem(at: group.appendingPathComponent(self.file)) }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: self.notifications)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: self.notifications)
    }

    private static func tell(_ id: String, _ title: String, _ body: String, after seconds: TimeInterval)
    {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = id == self.notifications[0] ? nil : .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
    }
}

/// Above the updater's tabs, over everything, and never in the way of a finger.
@MainActor
final class TandemPanel
{
    private let box = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
    private let title = UILabel(), detail = UILabel(), bar = UIProgressView(progressViewStyle: .default)
    private let wheel = UIActivityIndicatorView(style: .medium)

    init()
    {
        self.box.isUserInteractionEnabled = false
        self.box.layer.cornerRadius = 18
        self.box.layer.cornerCurve = .continuous
        self.box.clipsToBounds = true
        self.title.font = .preferredFont(forTextStyle: .headline)
        self.detail.font = .preferredFont(forTextStyle: .footnote)
        self.detail.textColor = .secondaryLabel
        for label in [self.title, self.detail] { label.numberOfLines = 0; label.adjustsFontForContentSizeCategory = true }
        self.wheel.setContentHuggingPriority(.required, for: .horizontal)
        let head = UIStackView(arrangedSubviews: [self.title, self.wheel])
        head.spacing = 8
        let all = UIStackView(arrangedSubviews: [head, self.detail, self.bar])
        all.axis = .vertical
        all.spacing = 6
        all.setCustomSpacing(12, after: self.detail)
        all.translatesAutoresizingMaskIntoConstraints = false
        self.box.contentView.addSubview(all)
        NSLayoutConstraint.activate([
            all.topAnchor.constraint(equalTo: self.box.contentView.topAnchor, constant: 14),
            all.bottomAnchor.constraint(equalTo: self.box.contentView.bottomAnchor, constant: -16),
            all.leadingAnchor.constraint(equalTo: self.box.contentView.leadingAnchor, constant: 16),
            all.trailingAnchor.constraint(equalTo: self.box.contentView.trailingAnchor, constant: -16),
        ])
    }

    func show(_ title: String, _ detail: String, _ part: Float, isEnd: Bool = false)
    {
        let isNew = self.detail.text != detail
        self.title.text = title
        self.detail.text = detail
        if isEnd { self.wheel.stopAnimating() } else { self.wheel.startAnimating() }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return }
        if self.box.superview !== window
        {
            self.bar.progress = 0
            self.box.removeFromSuperview()
            self.box.translatesAutoresizingMaskIntoConstraints = false
            window.addSubview(self.box)
            let wide = self.box.widthAnchor.constraint(equalTo: window.safeAreaLayoutGuide.widthAnchor, constant: -32)
            wide.priority = .defaultHigh
            NSLayoutConstraint.activate([
                wide,
                self.box.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
                self.box.centerXAnchor.constraint(equalTo: window.centerXAnchor),
                self.box.bottomAnchor.constraint(equalTo: window.safeAreaLayoutGuide.bottomAnchor, constant: -64),
            ])
            window.layoutIfNeeded()
        }
        window.bringSubviewToFront(self.box)
        self.bar.setProgress(part, animated: true)
        if isNew { UIAccessibility.post(notification: .announcement, argument: "\(title). \(detail)") }
    }

    func hide()
    {
        self.box.removeFromSuperview()
    }
}

/// iOS closes Tandem while it is replaced, so the unpacked copy of that installation stays: 125 MB each time, 690 MB after one day
/// (seen on the phone, 30 December 2026). Taken away at the next start.
enum TandemTidy
{
    /// Where a newer Tandem is loaded to (TandemUpdates).
    static let download = "TandemUpdate"

    static func start()
    {
        DispatchQueue.global(qos: .utility).async
        {
            let files = FileManager.default, keys: Set<URLResourceKey> = [.contentModificationDateKey, .isDirectoryKey]
            // one that is still being installed is younger
            let old = { (url: URL) in ((try? url.resourceValues(forKeys: keys))?.contentModificationDate).map { $0.timeIntervalSinceNow < -3600 } ?? false }
            var gone = 0
            for folder in (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: Array(keys))) ?? []
            {
                let inside = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
                if !inside.isEmpty, old(folder), inside.allSatisfy({ ["App.app", "App.ipa"].contains($0.lastPathComponent) || folder.lastPathComponent == self.download })
                {
                    if (try? files.removeItem(at: folder)) != nil { gone += 1 }
                }
                else if folder.lastPathComponent == "com.SideStore.SideStore-Inbox"
                {
                    // iOS's copies of the .ipa files that were picked
                    for file in inside where file.pathExtension == "ipa" && old(file) { if (try? files.removeItem(at: file)) != nil { gone += 1 } }
                }
            }
            debugLog("[Tandem] tidy: \(gone) leftovers of earlier installations taken away")
        }
    }
}
