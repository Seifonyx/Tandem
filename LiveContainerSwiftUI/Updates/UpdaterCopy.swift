//
//  UpdaterCopy.swift
//  Tandem
//
//  Keeps the updater (SideStore) up to date without a new Tandem: a newer one is downloaded, compared with its fingerprint,
//  signed with Tandem's certificate and put beside the one Tandem came with. TDUpdater.m decides which is opened.
//

import CryptoKit
import Foundation
import UserNotifications

@MainActor
enum UpdaterCopy {
    private static let offerURL = URL(string: "https://raw.githubusercontent.com/Seifonyx/Tandem/main/updater.json")!
    private static let name = "SideStoreApp.framework"
    private static let brokenKey = "TDUpdaterBroken"
    private static var folder: URL { LCPath.docPath.appendingPathComponent("SideStore/TandemUpdater", isDirectory: true) }
    private static var copy: URL { folder.appendingPathComponent(name) }
    private static var isBusy = false
    /// The last look didn't get to its end, so there may be a newer one that isn't here yet.
    private(set) static var isUnsure = false

    private static func build(of place: URL) -> Int {
        (NSDictionary(contentsOf: place.appendingPathComponent("TDUpdater.plist"))?["build"] as? NSNumber)?.intValue ?? 0
    }

    /// With every look for updates.
    static func look() async {
        guard UserDefaults.sideStoreExist(), !isBusy, DataManager.shared.model.multiLCStatus != 2 else { return }
        isBusy = true
        // it is a big file: leaving Tandem for a moment mustn't cut it off
        let time = ExtraTime()
        defer {
            isBusy = false
            time.giveBack()
        }
        let fm = FileManager.default
        let inside = build(of: Bundle.main.bundleURL.appendingPathComponent("Frameworks/\(name)"))
        let starts = Int((try? String(contentsOf: folder.appendingPathComponent("starts"), encoding: .utf8)) ?? "") ?? 0
        var now = build(of: copy)
        if now > 0, starts >= 2 {
            log("build \(now) didn't start \(starts) times, back to \(inside)")
            UserDefaults.standard.set(now, forKey: brokenKey)
        }
        if now > 0, starts >= 2 || UpdaterRules.isLeftOver(copy: now, inside: inside) {
            try? fm.removeItem(at: folder.appendingPathComponent("starts"))
            try? fm.removeItem(at: copy)
            now = 0
        }
        do {
            // a new certificate makes what the old one signed useless
            if now > 0, !isSigned(copy) {
                log("build \(now) is signed again")
                try await sign(copy)
            }
            var request = URLRequest(url: offerURL, timeoutInterval: 20)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)" }
            isUnsure = false
            let offer = try JSONDecoder().decode(UpdaterOffer.self, from: data)
            try keep(UpdaterRules.settings(offer))
            let tandem = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            guard UpdaterRules.wants(offer, inside: inside, copy: now, broken: UserDefaults.standard.integer(forKey: brokenKey), tandem: tandem) else { return }
            try await install(offer)
            log("build \(offer.build) instead of \(max(now, inside))")
        } catch {
            // only a broken connection is tried again soon: anything else would load the big file over and over
            isUnsure = error is URLError
            log("could not be renewed: \(error.localizedDescription)")
        }
    }

    /// Before the updater is opened to install something: a newer one that is on its way comes first.
    static func finish() async {
        while isBusy { try? await Task.sleep(nanoseconds: 300_000_000) }
        if isUnsure { await look() }
    }

    /// SideStoreSupport hands them to the updater when it starts. A value the person chose there goes first.
    private static func keep(_ settings: [String: String]) throws {
        let place = folder.appendingPathComponent("settings.plist")
        guard (NSDictionary(contentsOf: place) as? [String: String] ?? [:]) != settings else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0).write(to: place, options: .atomic)
        log("sign-in details renewed: \(settings.count)")
    }

    private static func install(_ offer: UpdaterOffer) async throws {
        let fm = FileManager.default
        let (file, response) = try await URLSession.shared.download(for: URLRequest(url: offer.url))
        defer { try? fm.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)" }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let work = folder.appendingPathComponent("new", isDirectory: true)
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let isGood = try await Task.detached(priority: .utility) { () -> Bool in
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            let mark = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard mark == offer.sha256.lowercased(), ExtensionRules.safeNames(inZip: data) != nil else { return false }
            return extract(file.path, work.path, Progress.discreteProgress(totalUnitCount: 100)) == 0
        }.value
        let new = work.appendingPathComponent(name)
        guard isGood, build(of: new) == offer.build else { throw "td.updates.badFile".loc }
        try await sign(new)
        try? fm.removeItem(at: folder.appendingPathComponent("starts"))
        if fm.fileExists(atPath: copy.path) {
            _ = try fm.replaceItemAt(copy, withItemAt: new)
        } else {
            try fm.moveItem(at: new, to: copy)
        }
    }

    private static func isSigned(_ place: URL) -> Bool {
        checkCodeSignature((place.appendingPathComponent("SideStore").path as NSString).utf8String)
    }

    private static func sign(_ place: URL) async throws {
        guard LCSharedUtils.certificatePassword() != nil else { throw "no certificate" }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            LCUtils.signAppBundle(with: place) { success, error in
                if success { done.resume() } else { done.resume(throwing: error ?? ("lc.common.error".loc as Error)) }
            }
        }
        guard isSigned(place) else { throw "lc.common.error".loc }
    }

    // MARK: running out

    /// iOS keeps the warnings itself, so they come even when Tandem isn't opened. Each renewal moves them.
    static func planWarnings() async {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let data = try? Data(contentsOf: url),
              let inside = UpdaterRules.end(ofProfile: data) else { return }
        let renewals = LCSharedUtils.appGroupPath()?.appendingPathComponent("TandemUpdater/widget_data.json")
        let renewed = renewals.flatMap { try? Data(contentsOf: $0) }.flatMap { UpdaterRules.end(ofRenewals: $0) }
        let end = max(inside, renewed ?? inside)
        let center = UNUserNotificationCenter.current(), names = ["td.runsout.0", "td.runsout.1"]
        center.removePendingNotificationRequests(withIdentifiers: names)
        for (name, date) in zip(names.reversed(), UpdaterRules.warnings(end: end, now: Date()).reversed()) {
            let content = UNMutableNotificationContent()
            content.title = "td.runsout.title".loc
            content.body = String(format: "td.runsout.body %@".loc, end.formatted(date: .abbreviated, time: .shortened))
            content.sound = .default
            let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            try? await center.add(UNNotificationRequest(identifier: name, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false)))
        }
        log("Tandem opens until \(end)\(end > inside ? ", renewed on the phone" : "")")
    }

    private static func log(_ message: String) { TandemLog.write("updater: \(message)") }
}
