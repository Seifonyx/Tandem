//
//  UpdateLinks.swift
//  Tandem
//
//  Where each app gets its updates from. Tandem finds that out itself for apps installed from a source or from GitHub;
//  for the others it is a link that is added once.
//

import SwiftUI

@MainActor
enum UpdateLinks {
    /// Where to look for apps that came as a file. Only for apps that say who they are.
    private static let known: [(bundle: String, library: String?, project: String)] = [
        ("io.github.taglens.app", nil, "Seifonyx/TagLens"),
        // Spotify's ID: only the one with Vesper in it
        ("com.spotify.client", "spotifyglass.dylib", "Seifonyx/Vesper"),
    ]

    static func addKnown(to apps: [LCAppModel]) {
        for app in apps where app.appInfo.updateOrigin == nil {
            guard let entry = known.first(where: { $0.bundle == app.bundleIdentifier }),
                  entry.library.map({ name in libraries(of: app).contains { $0.lastPathComponent == name } }) ?? true else { continue }
            app.appInfo.updateOrigin = UpdateOrigin(project: entry.project).stored
            TandemLog.write("updates: \(app.displayName) now updates from \(entry.project)")
        }
    }

    /// The code an app has beside its own: inside it, and in its tweak folder.
    static func libraries(of app: LCAppModel) -> [URL] {
        var folders: [URL] = []
        if let bundle = app.appInfo.bundlePath() { folders.append(URL(fileURLWithPath: bundle).appendingPathComponent("Frameworks")) }
        if let tweaks = app.appInfo.tweakFolder, !tweaks.isEmpty {
            folders.append((app.uiIsShared ? LCPath.lcGroupTweakPath : LCPath.tweakPath).appendingPathComponent(tweaks))
        }
        return folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "dylib" }
        }
    }

    /// Which release this app is now. Read anew each time for an app of which only files are replaced: it may have done
    /// that itself.
    static func installed(_ app: LCAppModel, in releases: [GitHubReleases.Release], content: GitHubReleases.Content) async -> GitHubReleases.Release? {
        if case .files(let files) = content {
            let places = libraries(of: app).filter { files[$0.lastPathComponent] != nil }
            return await Task.detached(priority: .utility) {
                let data = places.compactMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
                return GitHubReleases.installed(releases, versions: [], libraries: data)
            }.value
        }
        let folder: String = app.appInfo.bundlePath() ?? ""
        let build = NSDictionary(contentsOfFile: folder + "/Info.plist")?["CFBundleVersion"] as? String
        return GitHubReleases.installed(releases, versions: [app.version] + (build.map { [$0] } ?? []), libraries: [])
    }

    static func isWebsite(_ app: LCAppModel) -> Bool { app.bundleIdentifier.hasPrefix(SiteRules.bundlePrefix) }

    /// Can't update by itself until it gets a link.
    static func needsLink(_ app: LCAppModel) -> Bool {
        app.appInfo.updateOrigin == nil && !app.appInfo.ignoresUpdates && !isWebsite(app)
    }

    /// Looks whether the link has something for this app before it is kept. Throws what to tell the person.
    static func set(_ link: String, testBuilds: Bool, for app: LCAppModel) async throws {
        if let project = GitHubReleases.project(link) {
            let releases = try await UpdateManager.releases(of: project)
            let names = Set(libraries(of: app).map(\.lastPathComponent))
            guard let newest = GitHubReleases.newest(releases, testBuilds: testBuilds, app: app.displayName, libraries: names) else {
                throw String(format: (testBuilds ? "td.links.nothing %@" : "td.links.nothingFinished %@").loc, app.displayName)
            }
            let version = await installed(app, in: releases, content: newest.content)?.version ?? UpdateOrigin.unknown
            app.appInfo.updateOrigin = UpdateOrigin(project: project, version: version, testBuilds: testBuilds).stored
        } else {
            guard let url = SiteRules.address(link) else { throw "td.links.notALink".loc }
            guard let (source, _) = try? await AltStoreSourceLoader.load(from: url) else { throw "td.links.notASource".loc }
            let own = source.apps.filter { $0.bundleIdentifier == app.bundleIdentifier }
            guard own.count == 1 else { throw String(format: "td.links.nothing %@".loc, app.displayName) }
            app.appInfo.updateOrigin = UpdateOrigin(source: url.absoluteString, name: own[0].name, version: app.version).stored
        }
        app.appInfo.ignoresUpdates = false
        TandemLog.write("updates: \(app.displayName) got a link")
    }

    static func about(_ app: LCAppModel) -> String {
        if isWebsite(app) { return "td.links.website".loc }
        if app.appInfo.ignoresUpdates { return "td.links.off".loc }
        guard let origin = UpdateOrigin(app.appInfo.updateOrigin) else { return "td.links.none".loc }
        return origin.project ?? URL(string: origin.source)?.host ?? origin.source
    }
}

extension LCAppModel: Identifiable {}

/// Every app and where its updates come from.
struct UpdateLinksView: View {
    @ObservedObject private var model = DataManager.shared.model
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @State private var editing: LCAppModel?
    @State private var version = 0

    var body: some View {
        List {
            Section {
                ForEach(model.apps + (model.isHiddenAppUnlocked ? model.hiddenApps : []), id: \.self) { app in
                    Button { editing = app } label: {
                        HStack(spacing: 12) {
                            IconImageView(icon: app.appInfo.iconIsDarkIcon(darkModeIcon)).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.displayName).foregroundStyle(.primary)
                                Text(UpdateLinks.about(app))
                                    .font(.footnote)
                                    .foregroundStyle(UpdateLinks.needsLink(app) ? Color.orange : Color.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .disabled(UpdateLinks.isWebsite(app))
                }
            } footer: {
                Text("td.links.about".loc)
            }
            .id(version)
        }
        .navigationTitle("td.links.title".loc)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing, onDismiss: { version += 1 }) { UpdateLinkView(app: $0) }
    }
}

/// One app's link.
struct UpdateLinkView: View {
    let app: LCAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var link: String
    @State private var testBuilds: Bool
    @State private var problem = ""
    @State private var isLooking = false

    init(app: LCAppModel) {
        self.app = app
        let origin = UpdateOrigin(app.appInfo.updateOrigin)
        _link = State(initialValue: origin?.project.map { "https://github.com/\($0)" } ?? origin?.source ?? "")
        _testBuilds = State(initialValue: origin?.testBuilds ?? false)
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("td.links.link".loc, text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if GitHubReleases.project(link) != nil {
                        Toggle("td.links.testBuilds".loc, isOn: $testBuilds)
                    }
                } footer: {
                    Text(problem.isEmpty ? "td.links.link.about".loc : problem)
                        .foregroundStyle(problem.isEmpty ? Color.secondary : Color.red)
                }
                if app.appInfo.updateOrigin != nil {
                    Button("td.links.remove".loc, role: .destructive) {
                        app.appInfo.updateOrigin = nil
                        // or a known link would be back with the next look
                        app.appInfo.ignoresUpdates = true
                        dismiss()
                    }
                }
            }
            .navigationTitle(app.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isLooking { ProgressView() } else { Button("td.links.save".loc, action: save).disabled(link.isEmpty) }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func save() {
        isLooking = true
        problem = ""
        Task { @MainActor in
            defer { isLooking = false }
            do {
                try await UpdateLinks.set(link, testBuilds: testBuilds, for: app)
                dismiss()
                await UpdateManager.shared.checkNow()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
