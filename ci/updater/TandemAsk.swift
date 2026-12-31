
// MARK: - Tandem

import UIKit

/// A newer Tandem is offered when a person opens the updater, and installed with one tap. Someone who tapped Update in Tandem
/// (UpdateManager.updateTandem) isn't asked again. Added by ci/updater/changes.py.
enum TandemAsk
{
    private static let notification = "io.github.seifonyx.tandem.update", file = "TandemUpdater/wanted"
    @MainActor private static var isBusy = false
    /// Not offered again until the updater is opened anew.
    @MainActor private static var refused: String?

    static func start()
    {
        guard #available(iOS 17.0, tvOS 17.0, *) else { return }
        Task { @MainActor in
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in await self.look() }
            }
            // Tandem asks while the updater is open already: that doesn't make it active again
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
                guard #available(iOS 17.0, tvOS 17.0, *) else { return }
                Task { @MainActor in await TandemAsk.look() }
            }, self.notification as CFString, nil, .deliverImmediately)
            // its first screen comes first
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await self.look()
        }
    }

    @available(iOS 17.0, tvOS 17.0, *)
    @MainActor
    private static func look() async
    {
        guard !self.isBusy else { return }
        self.isBusy = true
        defer { self.isBusy = false }
        let isWanted = self.takeWish()
        var isAsked = isWanted
        debugLog("[Tandem] update: looks, \(isWanted ? "asked for in Tandem" : "not asked for"), Wi-Fi \(TandemNetwork.hasWiFi ? "on" : "off")")
        // a shortcut that renews installs it anyway
        guard isWanted || (UIApplication.shared.applicationState == .active && Date().timeIntervalSince(TandemUpdates.renewed) > 600) else { return }
        guard TandemNetwork.hasWiFi else
        {
            if isWanted { await self.say(NSLocalizedString("Tandem needs Wi-Fi", comment: ""), NSLocalizedString("Connect to Wi-Fi, then tap Update again.", comment: "")) }
            return
        }
        do
        {
            try await DatabaseManager.shared.start()
            guard let offer = try await TandemUpdates.newest() else
            {
                if isWanted { await self.say(NSLocalizedString("Tandem is up to date", comment: ""), nil) }
                return
            }
            if !isWanted
            {
                guard self.refused != offer.version, Date().timeIntervalSince(TandemUpdates.renewed) > 600 else { return }
                guard let isTaken = await self.say(String(format: NSLocalizedString("Tandem %@ is ready", comment: ""), offer.version),
                                             NSLocalizedString("WireGuard has to be on. Tandem closes for a moment while it is installed.", comment: ""), yes: NSLocalizedString("Install", comment: "")) else { return }
                // Update tapped in Tandem meanwhile: this answer is the newer one
                _ = self.takeWish()
                debugLog("[Tandem] update: \(offer.version) offered, \(isTaken ? "taken" : "not now")")
                guard isTaken else { self.refused = offer.version; return }
                isAsked = true
            }
            else { debugLog("[Tandem] update: \(offer.version) was asked for in Tandem") }
            TandemProgress.loads(offer.version)
            defer { TandemProgress.loads(nil) }
            try await TandemUpdates.install(offer, isRenewal: false)
        }
        catch is CancellationError {}
        catch
        {
            debugLog("[Tandem] update: \(error.localizedDescription)")
            // nobody asked for anything yet when only the list couldn't be read
            if isAsked { await self.say(NSLocalizedString("Tandem wasn't updated", comment: ""), error.localizedDescription) }
        }
    }

    @MainActor
    private static func takeWish() -> Bool
    {
        guard let place = Bundle.main.altstoreAppGroup.flatMap({ FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) })?.appendingPathComponent(self.file),
              let date = (try? FileManager.default.attributesOfItem(atPath: place.path))?[.modificationDate] as? Date else { return false }
        try? FileManager.default.removeItem(at: place)
        return abs(date.timeIntervalSinceNow) < 120
    }

    /// The updater's own screen, once it has stayed the same for a second: its first one gives way to another while it starts, and would
    /// take a question with it.
    @MainActor
    private static func screen() async -> UIViewController?
    {
        var last: UIViewController?, times = 0
        for _ in 0 ..< 30
        {
            let top = UIApplication.shared.topViewController()
            if let top, top.viewIfLoaded?.window != nil, !(top is UIAlertController), !top.isBeingPresented, !top.isBeingDismissed, top === last { times += 1 } else { times = 0 }
            if times == 3 { return top }
            last = top
            try? await Task.sleep(nanoseconds: 330_000_000)
        }
        return nil
    }

    /// True for a tap on `yes`, nil when there was no screen to ask on.
    @discardableResult
    @MainActor
    private static func say(_ title: String, _ text: String?, yes: String? = nil) async -> Bool?
    {
        guard let top = await self.screen() else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
            if let yes
            {
                alert.addAction(UIAlertAction(title: NSLocalizedString("Later", comment: ""), style: .cancel) { _ in continuation.resume(returning: false) })
                let action = UIAlertAction(title: yes, style: .default) { _ in continuation.resume(returning: true) }
                alert.addAction(action)
                alert.preferredAction = action
            }
            else { alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default) { _ in continuation.resume(returning: true) }) }
            top.present(alert, animated: true)
        }
    }
}
