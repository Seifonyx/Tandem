//
//  UpdateManager.swift
//  Tandem
//
//  Looks in the person's sources for newer versions of the apps in Tandem, and installs them.
//

import Foundation
import Network
import SwiftUI

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()
    nonisolated static let automaticKey = "TDUpdateAutomatically"

    struct Update: Identifiable {
        let app: LCAppModel
        let found: FoundUpdate
        var id: String { app.appInfo.relativeBundlePath }
    }

    @Published private(set) var updates: [Update] = []
    @Published private(set) var installing: String?

    /// Installs one update; the app list does it, as it does every install.
    typealias Installer = @MainActor (Update) async throws -> Void

    private var lastCheck = Date.distantPast
    private var isChecking = false
    /// Not tried again by itself until Tandem is opened anew.
    private var failed: Set<String> = []
    private let network = NWPathMonitor()

    private init() {
        UserDefaults.standard.register(defaults: [Self.automaticKey: true])
        network.start(queue: .global(qos: .utility))
    }

    // MARK: looking

    /// Every hour at most, when Tandem comes on screen.
    func checkIfDue(install: @escaping Installer) async {
        if Date().timeIntervalSince(lastCheck) > 3600 { await check() }
        await installAutomatic(install)
    }

    func check() async {
        guard !isChecking, DataManager.shared.model.multiLCStatus != 2 else { return }
        isChecking = true
        defer { isChecking = false }
        let urls = (UserDefaults.standard.array(forKey: "LCAltStoreSourceURLs") as? [String] ?? []).compactMap { URL(string: $0) }
        guard !urls.isEmpty else {
            updates = []
            return
        }
        var entries: [UpdateEntry] = []
        for url in urls {
            do {
                let (source, _) = try await AltStoreSourceLoader.load(from: url)
                entries += source.apps.compactMap { app in
                    app.latestVersion.map {
                        UpdateEntry(source: url.absoluteString, sourceName: source.name, name: app.name, bundleID: app.bundleIdentifier,
                                    version: $0.version, url: $0.downloadURL)
                    }
                }
                lastCheck = Date()
            } catch {
                log("source \(url.host ?? "?") could not be read: \(error.localizedDescription)")
            }
        }
        let model = DataManager.shared.model
        let apps = model.apps + (model.isHiddenAppUnlocked ? model.hiddenApps : [])
        updates = apps.compactMap { app in
            guard !app.appInfo.ignoresUpdates else { return nil }
            return UpdateRules.find(bundleID: app.bundleIdentifier, version: app.version,
                                    origin: UpdateOrigin(app.appInfo.updateOrigin), in: entries).map { Update(app: app, found: $0) }
        }
        log("looked in \(urls.count) sources, \(updates.count) updates" + updates.map { ", \($0.app.displayName) \($0.found.entry.version)" }.joined())
    }

    // MARK: installing

    private func installAutomatic(_ install: @escaping Installer) async {
        guard UserDefaults.standard.bool(forKey: Self.automaticKey), !updates.isEmpty else { return }
        // apps are large: not over mobile data unless asked
        guard !network.currentPath.isExpensive, !network.currentPath.isConstrained else {
            log("waiting for Wi-Fi")
            return
        }
        for update in updates where update.found.isAutomatic && !failed.contains(update.id) && !isRunning(update.app) {
            do { try await run(update, install) } catch {}
        }
    }

    /// Everything the person can see in the list. Returns what went wrong, one line per app.
    func installAll(_ install: @escaping Installer) async -> [String] {
        var problems: [String] = []
        for update in updates {
            do { try await run(update, install) } catch { problems.append("\(update.app.displayName): \(error.localizedDescription)") }
        }
        return problems
    }

    func run(_ update: Update, _ install: Installer) async throws {
        guard installing == nil else { return }
        guard !isRunning(update.app) else { throw String(format: "td.updates.running %@".loc, update.app.displayName) }
        installing = update.id
        defer { installing = nil }
        let what = "\(update.app.displayName) \(update.app.version) to \(update.found.entry.version)"
        log("updating \(what), \(update.found.isAutomatic ? "from its own source" : "offered")")
        do {
            try await install(update)
            updates.removeAll { $0.id == update.id }
            log("updated \(what)")
        } catch {
            failed.insert(update.id)
            log("\(what) failed, the installed version stays: \(error.localizedDescription)")
            throw error
        }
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

/// Above the apps, only while there is something to update.
struct UpdatesSection: View {
    @ObservedObject private var manager = UpdateManager.shared
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    let install: UpdateManager.Installer
    let onProblem: (String) -> Void

    var body: some View {
        if !manager.updates.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("td.updates.title".loc).font(.title3.bold())
                    Spacer()
                    if manager.updates.count > 1 {
                        Button("td.updates.all".loc) {
                            Task {
                                let problems = await manager.installAll(install)
                                if !problems.isEmpty { onProblem(problems.joined(separator: "\n")) }
                            }
                        }
                        .disabled(manager.installing != nil)
                    }
                }
                ForEach(manager.updates) { update in
                    row(update)
                }
            }
            .padding(.horizontal)
            .padding(.top)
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
                        do { try await manager.run(update, install) } catch { onProblem(error.localizedDescription) }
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
