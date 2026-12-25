//
//  UpdateManager.swift
//  Tandem
//
//  Looks in the person's sources for newer versions of the apps in Tandem, and installs them.
//

import Foundation
import SwiftUI
import UIKit

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()
    nonisolated static let automaticKey = "TDUpdateAutomatically"
    private static let ownSource = URL(string: "https://raw.githubusercontent.com/Seifonyx/Tandem/main/altstore.json")!

    struct Update: Identifiable {
        let app: LCAppModel
        let found: FoundUpdate
        var id: String { app.appInfo.relativeBundlePath }
    }

    @Published private(set) var updates: [Update] = []
    @Published private(set) var installing: String?
    /// A newer Tandem. Only the store that installed Tandem can replace it.
    @Published private(set) var own: UpdateEntry?

    private var lastCheck = Date.distantPast
    private var isChecking = false
    private var isInstallingAutomatic = false
    /// Not tried again by itself until Tandem is opened anew.
    private var failed: Set<String> = []

    private init() {
        UserDefaults.standard.register(defaults: [Self.automaticKey: true])
    }

    // MARK: looking

    /// Every hour at most, when Tandem comes on screen.
    func checkIfDue() async {
        if Date().timeIntervalSince(lastCheck) > 3600 { await check() }
        if UserDefaults.standard.bool(forKey: Self.automaticKey), DataManager.shared.model.apps.contains(where: { $0.appInfo.updateOrigin != nil }) {
            await UpdateBackground.askToNotify()
        }
        await installAutomatic()
    }

    /// In the moment iOS gave (UpdateBackground).
    func updateInBackground() async {
        // one that was under way when Tandem was left goes on now
        while isInstallingAutomatic, !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
        await check()
        await installAutomatic()
    }

    func check() async {
        guard !isChecking, DataManager.shared.model.multiLCStatus != 2 else { return }
        isChecking = true
        defer { isChecking = false }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        if let entries = await entries(in: Self.ownSource) {
            own = UpdateRules.own(version, in: entries)
            if let own { log("Tandem \(own.version) is out, this is \(version)") }
        }
        let urls = (UserDefaults.standard.array(forKey: "LCAltStoreSourceURLs") as? [String] ?? []).compactMap { URL(string: $0) }
        guard !urls.isEmpty else {
            updates = []
            lastCheck = Date()
            return
        }
        var found: [UpdateEntry] = []
        for url in urls {
            if let entries = await entries(in: url) {
                found += entries
                lastCheck = Date()
            }
        }
        let model = DataManager.shared.model
        let apps = model.apps + (model.isHiddenAppUnlocked ? model.hiddenApps : [])
        updates = apps.compactMap { app in
            guard !app.appInfo.ignoresUpdates else { return nil }
            return UpdateRules.find(bundleID: app.bundleIdentifier, version: app.version,
                                    origin: UpdateOrigin(app.appInfo.updateOrigin), in: found).map { Update(app: app, found: $0) }
        }
        log("looked in \(urls.count) sources, \(updates.count) updates" + updates.map { ", \($0.app.displayName) \($0.found.entry.version)" }.joined())
    }

    private func entries(in url: URL) async -> [UpdateEntry]? {
        do {
            let (source, _) = try await AltStoreSourceLoader.load(from: url)
            return source.apps.compactMap { app in
                app.latestVersion.map {
                    UpdateEntry(source: url.absoluteString, sourceName: source.name, name: app.name, bundleID: app.bundleIdentifier,
                                version: $0.version, url: $0.downloadURL)
                }
            }
        } catch {
            log("source \(url.host ?? "?") could not be read: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: installing

    private func installAutomatic() async {
        guard UserDefaults.standard.bool(forKey: Self.automaticKey), !updates.isEmpty, !isInstallingAutomatic else { return }
        isInstallingAutomatic = true
        defer { isInstallingAutomatic = false }
        var done: [UpdateRules.Done] = []
        for update in updates where update.found.isAutomatic && !failed.contains(update.id) && !isRunning(update.app) {
            if Task.isCancelled { break }
            // apps are large: not over mobile data unless asked
            if (try? await run(update, onlyWiFi: true)) == true {
                done.append(.init(name: update.app.displayName, version: update.found.entry.version))
            }
        }
        if UIApplication.shared.applicationState != .active { await UpdateBackground.notify(done) }
    }

    /// Everything the person can see in the list. Returns what went wrong, one line per app.
    func installAll() async -> [String] {
        var problems: [String] = []
        for update in updates {
            do { try await run(update) } catch { problems.append("\(update.app.displayName): \(error.localizedDescription)") }
        }
        return problems
    }

    /// False when another update was being installed.
    @discardableResult
    func run(_ update: Update, onlyWiFi: Bool = false) async throws -> Bool {
        guard installing == nil else { return false }
        guard !isRunning(update.app) else { throw UpdateProblem.running(update.app.displayName) }
        installing = update.id
        defer { installing = nil }
        // some time to finish when Tandem is left in the middle
        let extra = ExtraTime()
        defer { extra.giveBack() }
        let what = "\(update.app.displayName) \(update.app.version) to \(update.found.entry.version)"
        log("updating \(what), \(update.found.isAutomatic ? "from its own source" : "offered")")
        do {
            try await UpdateInstaller.install(update, onlyWiFi: onlyWiFi, isRunning: isRunning)
            updates.removeAll { $0.id == update.id }
            log("updated \(what)")
            return true
        } catch {
            if canWait(error) {
                log("\(what) waits: \(error.localizedDescription)")
            } else {
                failed.insert(update.id)
                log("\(what) failed, the installed version stays: \(error.localizedDescription)")
            }
            throw error
        }
    }

    /// Nothing wrong with the update itself: the app was open, there was no Wi-Fi, or iOS wanted its time back. While
    /// the iPhone is locked anything may fail that works later.
    private func canWait(_ error: Error) -> Bool {
        error is UpdateProblem || error is CancellationError || error is URLError || !UIApplication.shared.isProtectedDataAvailable
    }

    /// Hands Tandem's own update to AltStore. False when it didn't open.
    func updateTandem(_ entry: UpdateEntry) async -> Bool {
        guard let link = UpdateRules.storeLink(entry.url, format: LCUtils.storeInstallURLScheme()) else { return false }
        let isOpened = await UIApplication.shared.open(link)
        log("Tandem \(entry.version) handed to the store: \(isOpened)")
        return isOpened
    }

    func ignore(_ update: Update) {
        update.app.appInfo.ignoresUpdates = true
        updates.removeAll { $0.id == update.id }
        log("no more updates for \(update.app.displayName)")
    }

    private func isRunning(_ app: LCAppModel) -> Bool {
        app.isAppRunning || app.uiContainers.contains {
            MultitaskManager.isUsing(container: $0.folderName) || LCSharedUtils.getContainerUsingLCScheme(withFolderName: $0.folderName) != nil
        }
    }

    private func log(_ message: String) {
        TandemLog.write("updates: \(message)")
    }
}

/// The half minute iOS allows after Tandem is left. Not given back in time, iOS would close Tandem and every app in it.
@MainActor
private final class ExtraTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Tandem update") { [weak self] in self?.giveBack() }
    }

    func giveBack() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Above the apps, only while there is something to update.
struct UpdatesSection: View {
    @ObservedObject private var manager = UpdateManager.shared
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    let onProblem: (String) -> Void

    var body: some View {
        if !manager.updates.isEmpty || manager.own != nil {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("td.updates.title".loc).font(.title3.bold())
                    Spacer()
                    if manager.updates.count > 1 {
                        Button("td.updates.all".loc) {
                            Task {
                                let problems = await manager.installAll()
                                if !problems.isEmpty { onProblem(problems.joined(separator: "\n")) }
                            }
                        }
                        .disabled(manager.installing != nil)
                    }
                }
                if let own = manager.own { tandemRow(own) }
                ForEach(manager.updates) { update in
                    row(update)
                }
            }
            .padding(.horizontal)
            .padding(.top)
        }
    }

    private func tandemRow(_ entry: UpdateEntry) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "square.on.square")
                .font(.title2)
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(String(format: "td.updates.tandem %@".loc, entry.version)).lineLimit(1)
                Text("td.updates.tandem.about".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("td.updates.update".loc) {
                Task {
                    if !(await manager.updateTandem(entry)) { onProblem("td.updates.tandem.noStore".loc) }
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(manager.installing != nil)
        }
    }

    private func row(_ update: UpdateManager.Update) -> some View {
        HStack(spacing: 12) {
            IconImageView(icon: update.app.appInfo.iconIsDarkIcon(darkModeIcon))
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(update.app.displayName).lineLimit(1)
                Text(String(format: "td.updates.from %@ %@".loc, update.found.entry.version, update.found.entry.sourceName))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if manager.installing == update.id {
                ProgressView()
            } else {
                Button("td.updates.update".loc) {
                    Task {
                        do { try await manager.run(update) } catch { onProblem(error.localizedDescription) }
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(manager.installing != nil)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("td.updates.ignore".loc, systemImage: "bell.slash") { manager.ignore(update) }
        }
    }
}
