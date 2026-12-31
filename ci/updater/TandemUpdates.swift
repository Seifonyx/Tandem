
// MARK: - Tandem

/// Newer versions are installed together with the renewal, without being asked for each. Tandem itself comes last, because iOS
/// closes it for that. Added by ci/updater/changes.py.
/// SideStore ties the app it is in to its own list, which knows nothing of Tandem. So Tandem's list is read here (TandemOffer), and its
/// .ipa installed like one that a person picked.
@available(iOS 17.0, tvOS 17.0, *)
@MainActor
enum TandemUpdates
{
    private static var offer: TandemOffer?
    private static var isInstalling = false
    /// When a shortcut began a renewal: nobody is asked anything in the middle of it.
    static private(set) var renewed = Date.distantPast

    /// The lists of apps are read again. Without them it is only a renewal.
    static func look() async
    {
        self.renewed = Date()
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
        if tandem { return await self.installTandem() ? [StoreApp.altstoreAppID] : [] }
        let waiting = InstalledApp.fetchActiveApps(in: DatabaseManager.shared.viewContext).filter {
            $0.hasUpdate && $0.bundleIdentifier != StoreApp.altstoreAppID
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

    static func isWaiting() async -> Bool
    {
        self.offer = nil
        guard TandemNetwork.hasWiFi else { return false }
        do { self.offer = try await self.newest() } catch { debugLog("[TandemUpdates] Tandem's list couldn't be read: \(error.localizedDescription)") }
        return self.offer != nil
    }

    /// Nil when Tandem is the newest already.
    static func newest() async throws -> TandemOffer?
    {
        guard let installed = NSDictionary(contentsOf: Bundle.Info.activeBundleURL.appendingPathComponent("Info.plist"))?["CFBundleShortVersionString"] as? String else { return nil }
        var request = URLRequest(url: TandemOffer.list, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let offer = TandemOffer(list: data, installed: installed)
        debugLog("[TandemUpdates] Tandem \(installed) is installed, \(offer.map { "\($0.version) is there" } ?? "nothing newer is there")")
        return offer
    }

    private static func installTandem() async -> Bool
    {
        guard let offer = self.offer else { return false }
        self.offer = nil
        do { try await self.install(offer, isRenewal: true); return true } catch { return false }
    }

    /// When it works iOS closes Tandem before this comes back.
    static func install(_ offer: TandemOffer, isRenewal: Bool) async throws
    {
        guard !self.isInstalling else { throw CancellationError() }
        self.isInstalling = true
        defer { self.isInstalling = false }
        // TandemTidy takes it away when iOS closed Tandem
        let files = FileManager.default, folder = files.temporaryDirectory.appendingPathComponent(TandemTidy.download, isDirectory: true)
        defer { try? files.removeItem(at: folder) }
        do
        {
            let (loaded, response) = try await URLSession.shared.download(from: offer.url)
            defer { try? files.removeItem(at: loaded) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let ipa = folder.appendingPathComponent("Tandem-\(offer.version).ipa")
            try? files.removeItem(at: folder)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try files.moveItem(at: loaded, to: ipa)
            let isWhole = try await Task.detached
            {
                let data = try Data(contentsOf: ipa, options: .mappedIfSafe)
                guard Int64(data.count) == offer.size else { return false }
                return offer.sha256.map { wanted in SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == wanted } ?? true
            }.value
            guard isWhole else { throw URLError(.cannotDecodeContentData) }
            debugLog("[TandemUpdates] Tandem \(offer.version) is loaded and whole, it is installed now")
            // nothing runs after it. If it fails, what comes next is written over this
            if isRenewal { await TandemReport.write(nil) }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                _ = AppManager.shared.install(.url(ipa), presentingViewController: UIApplication.shared.topViewController()) { continuation.resume(with: $0.map { _ in }) }
            }
        }
        catch
        {
            debugLog("[TandemUpdates] Tandem \(offer.version) couldn't be installed: \(error.localizedDescription)")
            throw error
        }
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
