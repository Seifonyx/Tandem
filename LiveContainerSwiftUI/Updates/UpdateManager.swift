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

    @Published private(set) var waitsForLink: (UpdateEntry, Date)?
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
        // an open app is never updated, so its turn comes when it is closed
        NotificationCenter.default.addObserver(forName: Notification.Name("TDAppEnded"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                // its process still holds its files for a moment
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await self?.installAutomatic()
                await self?.renewWebsites()
            }
        }
    }

    // MARK: looking

    /// Every hour at most, when Tandem comes on screen.
    func checkIfDue() async {
        OwnInstallNotice.shared.look()
        RenewalStatus.shared.look()
        BackupAuto.shared.look()
        if Date().timeIntervalSince(lastCheck) > 3600 {
            await check()
        } else if UpdaterCopy.isUnsure {
            await UpdaterCopy.look()
        }
        if UserDefaults.standard.bool(forKey: Self.automaticKey), DataManager.shared.model.apps.contains(where: { $0.appInfo.updateOrigin != nil }) {
            await UpdateBackground.askToNotify()
        }
        await installAutomatic()
        await renewWebsites()
        await UpdaterCopy.planWarnings()
    }

    /// In the moment iOS or the daily renewal gave (UpdateBackground).
    /// - nobodyIsThere: an app that waits behind Tandem untouched may end for its update. It opens again when it is next on screen.
    func updateInBackground(nobodyIsThere: Bool = false) async {
        // one that was under way when Tandem was left goes on now
        while isInstallingAutomatic, !Task.isCancelled { try? await Task.sleep(nanoseconds: 500_000_000) }
        await check()
        if nobodyIsThere { await endForUpdates() }
        await installAutomatic()
    }

    private func endForUpdates() async {
        guard #available(iOS 16.0, *), UserDefaults.standard.bool(forKey: Self.automaticKey) else { return }
        let open = updates.filter { $0.found.isAutomatic && !failed.contains($0.id) && isRunning($0.app) && StageManager.shared.endForUpdate($0.id) }.map(\.app)
        // its process is ended after 3 seconds if it doesn't go by itself
        for _ in 0..<20 where open.contains(where: { isRunning($0) }) { try? await Task.sleep(nanoseconds: 250_000_000) }
    }

    /// After a link was added.
    func checkNow() async {
        await check()
        await installAutomatic()
    }

    static func releases(of project: String) async throws -> [GitHubReleases.Release] {
        guard let url = GitHubReleases.list(project) else { throw "td.links.notALink".loc }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw "td.links.noProject".loc }
        guard status == 200, let releases = GitHubReleases.read(data) else { throw "GitHub: HTTP \(status)" }
        return releases
    }

    func check() async {
        guard !isChecking, DataManager.shared.model.multiLCStatus != 2 else { return }
        isChecking = true
        defer { isChecking = false }
        await UpdaterCopy.look()
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        if let entries = await entries(in: Self.ownSource) {
            own = UpdateRules.own(version, in: entries)
            if let own { log("Tandem \(own.version) is out, this is \(version)") }
        }
        let model = DataManager.shared.model
        UpdateLinks.addKnown(to: model.apps + model.hiddenApps)
        let apps = model.apps + (model.isHiddenAppUnlocked ? model.hiddenApps : [])
        let origins = apps.filter { !$0.appInfo.ignoresUpdates }.compactMap { app in UpdateOrigin(app.appInfo.updateOrigin).map { (app: app, origin: $0) } }
        var addresses = UserDefaults.standard.array(forKey: "LCAltStoreSourceURLs") as? [String] ?? []
        // a link that was added for one app only
        for item in origins where item.origin.project == nil && !addresses.contains(item.origin.source) { addresses.append(item.origin.source) }
        let urls = addresses.compactMap { URL(string: $0) }
        let projects = Set(origins.compactMap(\.origin.project))
        guard !urls.isEmpty || !projects.isEmpty else {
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
        for project in projects {
            do {
                let releases = try await Self.releases(of: project)
                lastCheck = Date()
                for item in origins where item.origin.project == project {
                    let names = Set(UpdateLinks.libraries(of: item.app).map(\.lastPathComponent))
                    guard let any = GitHubReleases.newest(releases, testBuilds: true, app: item.app.displayName, libraries: names) else { continue }
                    var origin = item.origin
                    var isFiles = false
                    if case .files = any.content { isFiles = true }
                    if isFiles || origin.version == UpdateOrigin.unknown,
                       let now = await UpdateLinks.installed(item.app, in: releases, content: any.content), now.version != origin.version {
                        // someone who has a test version goes on getting them; nobody else does
                        if origin.version == UpdateOrigin.unknown, now.isTest { origin.testBuilds = true }
                        origin.version = now.version
                        item.app.appInfo.updateOrigin = origin.stored
                        log("\(item.app.displayName) is \(now.version)\(origin.testBuilds ? ", with test versions" : "")")
                    }
                    guard let newest = GitHubReleases.newest(releases, testBuilds: origin.testBuilds, app: item.app.displayName, libraries: names),
                          let page = URL(string: "https://github.com/\(project)/releases") else { continue }
                    var entry = UpdateEntry(source: item.origin.source, sourceName: "GitHub", name: item.origin.name,
                                            bundleID: item.app.bundleIdentifier, version: newest.version, url: page)
                    switch newest.content {
                    case .app(let url): entry.url = url
                    case .files(let files): entry.files = files
                    }
                    if !found.contains(entry) { found.append(entry) }
                }
            } catch {
                log("\(project) could not be read: \(error.localizedDescription)")
            }
        }
        updates = apps.compactMap { app in
            guard !app.appInfo.ignoresUpdates else { return nil }
            return UpdateRules.find(bundleID: app.bundleIdentifier, version: app.version,
                                    origin: UpdateOrigin(app.appInfo.updateOrigin), in: found).map { Update(app: app, found: $0) }
        }
        log("looked in \(urls.count) sources and \(projects.count) GitHub projects, \(updates.count) updates" + updates.map { ", \($0.app.displayName) \($0.found.entry.version)" }.joined())
    }

    private func entries(in url: URL) async -> [UpdateEntry]? {
        do {
            return try await SourceList.load(url).apps
        } catch {
            log("source \(url.host ?? "?") could not be read: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: installing

    /// Added websites get what a new Tandem brings for them. One that is open gets it when it is closed.
    private func renewWebsites() async {
        guard installing == nil, !BackupManager.isBusy, DataManager.shared.model.multiLCStatus != 2 else { return }
        for app in DataManager.shared.model.apps where Websites.isOld(app) && !isRunning(app) {
            let id: String = app.appInfo.relativeBundlePath
            guard !failed.contains(id), installing == nil else { continue }
            installing = id
            defer { installing = nil }
            let extra = ExtraTime()
            defer { extra.giveBack() }
            do {
                try await UpdateInstaller.renew(website: app, isRunning: isRunning)
                log("renewed the website \(app.displayName)")
            } catch {
                if !canWait(error) { failed.insert(id) }
                log("the website \(app.displayName) stays as it was: \(error.localizedDescription)")
            }
        }
        // a renewed one has nothing in it yet
        WebExtensions.shared.share()
    }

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
        guard installing == nil, !BackupManager.isBusy else { return false }
        guard !isRunning(update.app) else { throw UpdateProblem.running(update.app.displayName) }
        installing = update.id
        defer { installing = nil }
        // some time to finish when Tandem is left in the middle
        let extra = ExtraTime()
        defer { extra.giveBack() }
        // of an app that only gets new files, the version is that of those files
        let origin = update.found.entry.files.isEmpty ? nil : UpdateOrigin(update.app.appInfo.updateOrigin)
        let what = "\(update.app.displayName) \(origin?.version ?? update.app.version) to \(update.found.entry.version)"
        let began = Date()
        log("updating \(what), \(update.found.isAutomatic ? "from its own source" : "offered")")
        do {
            try await UpdateInstaller.install(update, onlyWiFi: onlyWiFi, isRunning: isRunning)
            updates.removeAll { $0.id == update.id }
            log("updated \(what)\(String(format: ", in %.0f s", Date().timeIntervalSince(began)))")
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

    /// The updater inside Tandem installs it (ci/updater/TandemAsk.swift), and AltStore only when there is none. False when that didn't open.
    func updateTandem(_ entry: UpdateEntry) async -> Bool {
        waitsForLink = nil
        await UpdaterCopy.finish()
        if UserDefaults.sideStoreExist(), let group = LCSharedUtils.appGroupPath(), Self.ask(in: group) {
            log("Tandem \(entry.version) handed to its own updater")
            LCUtils.openSideStore()
            // it may be open already
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName("io.github.seifonyx.tandem.update" as CFString), nil, nil, true)
            return true
        }
        guard let link = UpdateRules.storeLink(entry.url, format: LCUtils.storeInstallURLScheme()) else { return false }
        let isOpened = await UIApplication.shared.open(link)
        log("Tandem \(entry.version) handed to the store: \(isOpened)")
        return isOpened
    }

    /// Update was tapped, and the connection it needs is off. It goes on when Tandem is on screen again with the connection on.
    func waitForLink(_ entry: UpdateEntry) {
        waitsForLink = (entry, Date())
        log("Tandem \(entry.version) waits for WireGuard, which is off")
    }

    func lookForLink() {
        guard let (entry, since) = waitsForLink else { return }
        guard Date().timeIntervalSince(since) < 900 else { return waitsForLink = nil }
        guard !PhoneLink.isOff, installing == nil else { return }
        waitsForLink = nil
        log("WireGuard is on now")
        Task { _ = await updateTandem(entry) }
    }

    /// The person tapped Update, so the updater needn't ask again. It counts for two minutes.
    private static func ask(in group: URL) -> Bool {
        let folder = group.appendingPathComponent("TandemUpdater", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? Data().write(to: folder.appendingPathComponent("wanted"))) != nil
    }

    func ignore(_ update: Update) {
        update.app.appInfo.ignoresUpdates = true
        updates.removeAll { $0.id == update.id }
        log("no more updates for \(update.app.displayName)")
    }

    func isRunning(_ app: LCAppModel) -> Bool {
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
final class ExtraTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Tandem") { [weak self] in self?.giveBack() }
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
    @ObservedObject private var model = DataManager.shared.model
    @State private var linking: LCAppModel?
    @State private var isHandingOver = false
    private var unlinked: [LCAppModel] { model.apps.filter(UpdateLinks.needsLink) }

    var body: some View {
        OwnInstallRow()
        RenewalRow()
        BackupTroubleRow()
        BackupOfferRow(onProblem: onProblem)
        if !manager.updates.isEmpty || manager.own != nil || !unlinked.isEmpty {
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
                ForEach(unlinked, id: \.self) { app in
                    unlinkedRow(app)
                }
            }
            .sheet(item: $linking) { UpdateLinkView(app: $0) }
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
                Text(manager.waitsForLink == nil ? "td.updates.tandem.about".loc : "td.updates.tandem.link".loc)
                    .font(.footnote)
                    .foregroundStyle(manager.waitsForLink == nil ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if isHandingOver { ProgressView() }
            Button("td.updates.update".loc) {
                // a second tap goes on without it
                if manager.waitsForLink == nil, UserDefaults.sideStoreExist(), PhoneLink.isOff { return manager.waitForLink(entry) }
                isHandingOver = true
                Task {
                    if !(await manager.updateTandem(entry)) { onProblem("td.updates.tandem.noStore".loc) }
                    isHandingOver = false
                }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(manager.installing != nil || isHandingOver)
        }
    }

    private func unlinkedRow(_ app: LCAppModel) -> some View {
        HStack(spacing: 12) {
            IconImageView(icon: app.appInfo.iconIsDarkIcon(darkModeIcon))
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName).lineLimit(1)
                Text("td.links.needed".loc)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("td.links.add".loc) { linking = app }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("td.updates.ignore".loc, systemImage: "bell.slash") {
                app.appInfo.ignoresUpdates = true
                model.objectWillChange.send()
            }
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

extension SourceList {
    static func load(_ source: URL) async throws -> SourceList {
        let (data, response) = try await URLSession.shared.data(from: source)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) { throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(status)"]) }
        guard let list = SourceList(data, from: source) else { throw URLError(.cannotParseResponse) }
        return list
    }
}
