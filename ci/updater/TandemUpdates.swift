
// MARK: - Tandem

/// Newer versions are installed together with the renewal, without being asked for each. Tandem itself comes last, because iOS
/// closes it for that. Added by ci/updater/changes.py.
@available(iOS 17.0, tvOS 17.0, *)
@MainActor
enum TandemUpdates
{
    /// The lists of apps are read again. Without them it is only a renewal.
    static func look() async
    {
        guard TandemNetwork.hasWiFi else { return debugLog("[TandemUpdates] no Wi-Fi: only a renewal") }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once { continuation.resume() }
            AppManager.shared.updateAllSources { _ in once.run() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) { once.run() }
        }
    }

    /// Returns the IDs of the apps that are new now: they need no renewal. One that failed is renewed as it is.
    static func install(tandem: Bool) async -> Set<String>
    {
        guard TandemNetwork.hasWiFi else { return [] }
        let waiting = InstalledApp.fetchActiveApps(in: DatabaseManager.shared.viewContext).filter {
            $0.hasUpdate && ($0.bundleIdentifier == StoreApp.altstoreAppID) == tandem
        }
        var done: Set<String> = []
        for app in waiting
        {
            let id = app.bundleIdentifier
            let isDone = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                AppManager.shared.update(app, presentingViewController: nil) { result in
                    if case .failure(let error) = result { debugLog("[TandemUpdates] \(id): \(error.localizedDescription)") }
                    if case .success = result { continuation.resume(returning: true) } else { continuation.resume(returning: false) }
                }
            }
            if isDone { done.insert(id) }
        }
        return done
    }

    static func isWaiting() -> Bool
    {
        TandemNetwork.hasWiFi && InstalledApp.fetchActiveApps(in: DatabaseManager.shared.viewContext).contains { $0.hasUpdate && $0.bundleIdentifier == StoreApp.altstoreAppID }
    }

    private final class Once: @unchecked Sendable
    {
        private let lock = NSLock()
        private var work: (@Sendable () -> Void)?

        init(_ work: @escaping @Sendable () -> Void) { self.work = work }

        func run()
        {
            let now = self.lock.withLock { () -> (@Sendable () -> Void)? in
                defer { self.work = nil }
                return self.work
            }
            now?()
        }
    }
}
