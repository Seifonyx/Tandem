
// MARK: - Tandem

/// Renewing without Wi-Fi. On mobile data iOS lets nothing new in to its installer, in Airplane Mode it does. So everything that needs
/// the internet comes first, then Airplane Mode is on for as long as the installing takes. It needs a VPN that goes on in Airplane Mode
/// (Clash Mi): WireGuard stops there. Added by ci/updater/changes.py.
enum TandemNetwork
{
    /// Asked of the network itself: iOS's own answer isn't there yet right after the start.
    static var hasWiFi: Bool { minimuxer.network.isWifiSatisfied || self.has { $0.hasPrefix("en") } }

    static var isOnline: Bool { self.hasWiFi || self.has { $0.hasPrefix("pdp_ip") } }

    private static func has(_ isRight: (String) -> Bool) -> Bool
    {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        var next = first
        while let one = next?.pointee
        {
            next = one.ifa_next
            guard let address = one.ifa_addr, isRight(String(cString: one.ifa_name)), (Int32(one.ifa_flags) & IFF_UP) != 0 else { continue }
            // an address that begins with 169.254 or fe80 leads nowhere: a cable to a PC has one too
            switch Int32(address.pointee.sa_family)
            {
            case AF_INET:
                let number = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
                if number != 0, number >> 16 != 0xA9FE { return true }
            case AF_INET6:
                let start = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { ($0[0], $0[1]) } }
                if start.0 != 0xFE || start.1 & 0xC0 != 0x80 { return true }
            default: break
            }
        }
        return false
    }
}

final class TandemMobile: @unchecked Sendable
{
    static let shared = TandemMobile()

    private enum Stage: String { case idle, working, waitsForAirplaneMode, installing, airplaneModeMayEnd, done }

    private let lock = NSLock()
    private var stage = Stage.idle
    private var fault: Error?
    private var ended = Date.distantPast

    private static let notification = "tandem.mobile.waits"

    // MARK: What a renewal waits for

    /// Waits until iOS lets the updater in: Airplane Mode is on, or Wi-Fi is back.
    func waitForAirplaneMode() async -> Bool
    {
        if await self.isLetIn() { self.go(to: .installing); return true }
        if await self.isLetInDirectly() { self.go(to: .installing); return true }
        debugLog("[Tandem] mobile: everything is ready, now it needs Airplane Mode")
        self.go(to: .waitsForAirplaneMode)
        self.remindLater()
        await TandemProgress.waits(true)
        await TandemHint.shared.show(NSLocalizedString("Now Airplane Mode", comment: ""),
            NSLocalizedString("First switch on Clash Mi, because WireGuard stops in Airplane Mode. Then switch on Airplane Mode in Control Center and come back here. It goes on by itself then.", comment: ""))
        let start = Date()
        var isIn = false
        while !isIn, !Task.isCancelled, Date().timeIntervalSince(start) < 300
        {
            try? await Task.sleep(nanoseconds: 700_000_000)
            isIn = await self.isLetIn()
        }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.notification])
        await TandemHint.shared.hide()
        await TandemProgress.waits(false)
        debugLog("[Tandem] mobile: \(isIn ? "let in" : "not let in") after \(Int(Date().timeIntervalSince(start))) s, online \(TandemNetwork.isOnline)")
        self.go(to: .installing)
        return isIn
    }

    /// The phone's part is over. With `untilOnline` something that needs the internet comes next.
    func airplaneModeMayEnd(untilOnline: Bool) async
    {
        debugLog("[Tandem] mobile: Airplane Mode may end")
        self.go(to: .airplaneModeMayEnd)
        guard !TandemNetwork.isOnline else { return }
        await TandemHint.shared.show(NSLocalizedString("Airplane Mode off again", comment: ""),
            NSLocalizedString("The phone's part is done. Switch off Airplane Mode in Control Center.", comment: ""))
        let wait = Task {
            let start = Date()
            while !TandemNetwork.isOnline, Date().timeIntervalSince(start) < 120 { try? await Task.sleep(nanoseconds: 500_000_000) }
            await TandemHint.shared.hide()
        }
        if untilOnline { await wait.value }
    }

    private func isLetIn() async -> Bool
    {
        await minimuxer.network.refreshEndpoint()
        if case .success(true) = await isMinimuxerReady() { return true }
        return false
    }

    /// Without a VPN: the phone's own addresses. On mobile data they were seen to take a call (30 December 2026), so it is tried in earnest.
    private func isLetInDirectly() async -> Bool
    {
        let port = remotePairingPortCache
        for (name, address) in [("lo0", "127.0.0.1")] + TandemProbe.own() where !name.hasPrefix("pdp_ip")
        {
            let answer = await TandemProbe.knock(address, port)
            debugLog("[Tandem] directly, \(name): \(answer)")
            guard answer == "yes" else { continue }
            minimuxer.gateway.setDeviceEndpointIp(address)
            do
            {
                _ = try await minimuxer.gateway.fetchUDID()
                debugLog("[Tandem] directly, \(name): let in")
                return true
            }
            catch { debugLog("[Tandem] directly, \(name): not let in, \(error)") }
        }
        minimuxer.gateway.setDeviceEndpointIp("10.7.0.1")
        return false
    }

    /// Nobody is looking when a shortcut runs at night. iOS shows this one even when Tandem was paused by then.
    private func remindLater()
    {
        let content = UNMutableNotificationContent()
        content.title = NSLocalizedString("Not renewed: no Wi-Fi", comment: "")
        content.body = NSLocalizedString("Open Tandem on Wi-Fi and refresh, or use the shortcut for mobile data.", comment: "")
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: Self.notification, content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 290, repeats: false)))
    }

    // MARK: Shortcuts

    /// "Refresh All Apps" once more goes on with the renewal that is running, so a shortcut can switch Airplane Mode on and off in between:
    /// it comes back when everything is ready for Airplane Mode, and the next time when Airplane Mode may end.
    var takesOver: Bool
    {
        get async
        {
            let isRunning = self.lock.withLock { ![.idle, .done].contains(self.stage) || Date().timeIntervalSince(self.ended) < 600 }
            if isRunning { return true }
            // a phone that slept needs a moment for its Wi-Fi
            for _ in 0..<10
            {
                if TandemNetwork.hasWiFi { return false }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            return true
        }
    }

    /// Gives back what Shortcuts tells the person: only what really happened in this step.
    func step(_ work: @escaping @Sendable () async throws -> Void) async throws -> String
    {
        let isOnline = TandemNetwork.isOnline
        let before: Stage? = self.lock.withLock {
            if self.stage == .done, self.fault == nil, Date().timeIntervalSince(self.ended) < 600 { return nil }
            guard [.idle, .done].contains(self.stage) else { return self.stage }
            guard isOnline else { return nil }
            self.stage = .working
            self.fault = nil
            Task.detached {
                do { try await work(); self.end(nil) } catch { self.end(error) }
            }
            return .working
        }
        guard let before
        else
        {
            debugLog("[Tandem] mobile: nothing to do in this step, online \(isOnline)")
            return self.lock.withLock { self.stage == .done && self.fault == nil }
                ? NSLocalizedString("Already renewed a few minutes ago.", comment: "")
                : NSLocalizedString("Not renewed: there is no internet. Switch off Airplane Mode and try again.", comment: "")
        }
        debugLog("[Tandem] mobile: a step begins at \(before.rawValue), online \(isOnline)")
        let start = Date()
        while Date().timeIntervalSince(start) < 24
        {
            let (now, fault) = self.lock.withLock { (self.stage, self.fault) }
            switch now
            {
            case .waitsForAirplaneMode where before != .waitsForAirplaneMode || (TandemNetwork.isOnline && Date().timeIntervalSince(start) > 5):
                debugLog("[Tandem] mobile: a step ends, ready for Airplane Mode")
                return NSLocalizedString("Ready. Now Clash Mi and Airplane Mode on, then Refresh All Apps once more.", comment: "")
            case .airplaneModeMayEnd, .done:
                debugLog("[Tandem] mobile: a step ends at \(now.rawValue)\(fault.map { ", failed: \($0.localizedDescription)" } ?? "")")
                // a shortcut stops at an error: it must not stop while Airplane Mode is on
                if let fault, before == .working, TandemNetwork.isOnline { throw fault }
                if let fault { return String(format: NSLocalizedString("Not renewed: %@", comment: ""), fault.localizedDescription) }
                return NSLocalizedString("Your apps are renewed. Airplane Mode can go off.", comment: "")
            default: try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        debugLog("[Tandem] mobile: a step ends early, still \(self.lock.withLock { self.stage.rawValue })")
        return NSLocalizedString("Not finished yet. Run Refresh All Apps once more.", comment: "")
    }

    private func end(_ fault: Error?)
    {
        self.lock.withLock { self.stage = .done; self.fault = fault; self.ended = fault == nil ? Date() : .distantPast }
        debugLog("[Tandem] mobile: \(fault.map { "failed: \($0.localizedDescription)" } ?? "renewed")")
    }

    /// Only a shortcut's renewal has stages: in the app the person sees what comes next.
    private func go(to stage: Stage)
    {
        self.lock.withLock { if ![.idle, .done].contains(self.stage) { self.stage = stage } }
    }
}

/// Tells the person what to switch, when the updater is on screen.
@MainActor
final class TandemHint
{
    static let shared = TandemHint()
    private weak var alert: UIAlertController?

    func show(_ title: String, _ message: String)
    {
        self.hide()
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes.compactMap(\.keyWindow).first?.rootViewController ?? scenes.flatMap(\.windows).first?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("OK", comment: ""), style: .default))
        top.present(alert, animated: true)
        self.alert = alert
    }

    func hide()
    {
        self.alert?.dismiss(animated: true)
        self.alert = nil
    }
}
