//
//  WebExtensions.swift
//  Tandem
//
//  The ad blocker and the browser extensions the person added, for all websites or only some. Each website's app gets
//  a copy of what is on for it (WebsiteApp/Extensions.swift reads it); iOS makes such a copy without using space twice.
//

import Combine
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct WebExtension: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var version: String
    /// Where newer versions come from.
    var source: String?
}

@MainActor
final class WebExtensions: ObservableObject {
    static let shared = WebExtensions()
    static let ads = "ads"
    static let known: [(name: String, about: String, source: ExtensionRules.Source)] = [
        ("uBlock Origin Lite", "td.ext.known.ubol", .github("uBlockOrigin/uBOL-home")),
        ("Dark Reader", "td.ext.known.dark", .github("darkreader/darkreader")),
    ]
    /// Browser extensions came to apps with iOS 18.4. The ad blocker works on every one.
    static var canRun: Bool { if #available(iOS 18.4, *) { return true } else { return false } }

    @Published private(set) var list: [WebExtension] = []
    /// The name of the one being added.
    @Published private(set) var adding: String?
    @Published private(set) var adsVersion: String?
    @Published private var off: [String: [String]]

    private static let offKey = "TDExtensionsOff", adsKey = "TDAdList", lookKey = "TDExtensionsLooked"
    private let folder = LCPath.docPath.appendingPathComponent("Tandem/Extensions", isDirectory: true)
    private var listFile: URL { folder.appendingPathComponent("list.json") }
    private var adsFile: URL { folder.appendingPathComponent(ExtensionRules.ads) }
    private var adRules: URL { folder.appendingPathComponent(ExtensionRules.adRules, isDirectory: true) }
    /// The form iOS made of the list is only good for this iOS.
    private static let system = ProcessInfo.processInfo.operatingSystemVersionString.filter { $0.isLetter || $0.isNumber || $0 == "." }
    private var watching: AnyCancellable?
    private var isSharing = false, isSharingAgain = false, isLooking = false

    private init() {
        off = UserDefaults.standard.dictionary(forKey: Self.offKey) as? [String: [String]] ?? [:]
        list = (try? Data(contentsOf: listFile)).flatMap { try? JSONDecoder().decode([WebExtension].self, from: $0) } ?? []
        if FileManager.default.fileExists(atPath: adsFile.path) { adsVersion = UserDefaults.standard.string(forKey: Self.adsKey) }
    }

    func start() {
        guard DataManager.shared.model.multiLCStatus != 2 else { return }
        watching = DataManager.shared.model.$apps.debounce(for: .seconds(1), scheduler: RunLoop.main).sink { _ in
            Task { @MainActor in
                await WebExtensions.shared.lookIfDue()
                WebExtensions.shared.share()
            }
        }
        // a newer list or extension waits until the website is closed
        NotificationCenter.default.addObserver(forName: Notification.Name("TDAppEnded"), object: nil, queue: .main) { _ in
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                WebExtensions.shared.share()
            }
        }
    }

    // MARK: on and off

    /// - app: a website's folder name. Nil: every website, also ones added later.
    func isOn(_ id: String, for app: String?) -> Bool {
        !(off["*"] ?? []).contains(id) && (app == nil || !(off[app!] ?? []).contains(id))
    }

    func turn(_ id: String, on: Bool, for app: String?) {
        var ids = Set(off[app ?? "*"] ?? [])
        if on { ids.remove(id) } else { ids.insert(id) }
        off[app ?? "*"] = ids.isEmpty ? nil : ids.sorted()
        UserDefaults.standard.set(off, forKey: Self.offKey)
        share()
    }

    // MARK: adding

    func add(_ source: ExtensionRules.Source, name: String) async throws {
        guard adding == nil else { return }
        adding = name
        defer { adding = nil }
        let (url, _) = try await newest(source)
        try await install(try await download(url), source: source)
    }

    func add(file: URL) async throws {
        guard adding == nil else { return }
        adding = file.lastPathComponent
        defer { adding = nil }
        try await install(try Data(contentsOf: file), source: nil)
    }

    func remove(_ item: WebExtension) {
        list.removeAll { $0.id == item.id }
        for app in off.keys { off[app]?.removeAll { $0 == item.id } }
        UserDefaults.standard.set(off, forKey: Self.offKey)
        save()
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(ExtensionRules.folder(item.id)))
        log("removed \(item.name)")
        share()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(list).write(to: listFile, options: .atomic)
    }

    private func newest(_ source: ExtensionRules.Source) async throws -> (URL, String?) {
        switch source {
        case .file(let url): return (url, nil)
        case .github(let project):
            let releases = try await UpdateManager.releases(of: project)
            let usable = releases.filter { ExtensionRules.pick($0.files) != nil }
            guard let release = usable.first(where: { !$0.isTest }) ?? usable.first, let file = ExtensionRules.pick(release.files) else { throw "td.ext.nothing".loc }
            return (file.url, release.version)
        case .mozilla(let name):
            guard let name = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.%"))),
                  let url = URL(string: "https://addons.mozilla.org/api/v5/addons/addon/\(name)/"),
                  let found = ExtensionRules.mozilla(try await download(url)) else { throw "td.ext.nothing".loc }
            return (found.url, found.version)
        }
    }

    private func download(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) { throw "HTTP \(status)" }
        return data
    }

    private func install(_ data: Data, source: ExtensionRules.Source?) async throws {
        guard let start = ExtensionRules.zipStart(data) else { throw "td.ext.notOne".loc }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("extension-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let zip = work.appendingPathComponent("extension.zip"), unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try data.dropFirst(start).write(to: zip)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        guard await Task.detached(operation: { ExtensionRules.safeNames(inZip: Data(data.dropFirst(start))) != nil }).value else { throw "td.ext.notOne".loc }
        let result = await Task.detached { extract(zip.path, unpacked.path, Progress.discreteProgress(totalUnitCount: 100)) }.value
        guard result == 0 else { throw "td.ext.notOne".loc }

        // its files, or one folder with its files
        let inside = (try? fm.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)) ?? []
        guard let root = ([unpacked] + inside).first(where: { fm.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) }) else { throw "td.ext.notOne".loc }
        let file = root.appendingPathComponent("manifest.json")
        let text = try Data(contentsOf: file)
        guard let manifest = ExtensionRules.manifest(text) else { throw "td.ext.notOne".loc }
        if let changed = ExtensionRules.adapted(text) { try changed.write(to: file) }
        let messages = manifest.language.flatMap { try? Data(contentsOf: root.appendingPathComponent("_locales/\($0)/messages.json")) }
        let name = ExtensionRules.name(manifest.name, messages: messages)
        if #available(iOS 18.4, *) {
            // whether iOS can read it shows here, and not first in a website
            _ = try await WKWebExtension(resourceBaseURL: root)
        }

        let item = WebExtension(id: source?.stored ?? "file:" + name, name: name, version: manifest.version, source: source?.stored)
        let place = folder.appendingPathComponent(ExtensionRules.folder(item.id), isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if fm.fileExists(atPath: place.path) {
            _ = try fm.replaceItemAt(place, withItemAt: root)
        } else {
            try fm.moveItem(at: root, to: place)
        }
        if let index = list.firstIndex(where: { $0.id == item.id }) { list[index] = item } else { list.append(item) }
        save()
        log("\(name) \(manifest.version) is there")
        share()
    }

    // MARK: staying up to date

    /// Once a day at most, and only for someone with a website.
    func lookIfDue() async {
        guard !isLooking, DataManager.shared.model.apps.contains(where: Websites.isWebsite) else { return }
        let last = UserDefaults.standard.object(forKey: Self.lookKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 86400 || adsVersion?.hasSuffix(Self.system) != true else { return }
        isLooking = true
        defer { isLooking = false }
        do {
            // every new list has to be made ready and given to each website, so not every day
            let days = adsVersion.flatMap { Double($0.prefix { $0 != " " }) }.map { Date().timeIntervalSince1970 / 86400 - $0 } ?? 99
            if days >= 4 || adsVersion?.hasSuffix(Self.system) != true {
                let data = try await download(ExtensionRules.adList)
                guard await Task.detached(operation: { ExtensionRules.isAdList(data) }).value else { throw "td.ext.notOne".loc }
                guard let grouped = await Task.detached(operation: { ExtensionRules.grouped(data) }).value else { throw "td.ext.notOne".loc }
                let took = try await makeAdRules(grouped)
                let now = "\(Int(Date().timeIntervalSince1970 / 86400)) \(Self.system)"
                UserDefaults.standard.set(now, forKey: Self.adsKey)
                adsVersion = now
                log("ad list \(now), \(data.count / 1024) KB, ready in \(String(format: "%.1f", took)) s")
            }
            UserDefaults.standard.set(Date(), forKey: Self.lookKey)
        } catch {
            log("the ad list could not be made ready: \(error.localizedDescription)")
        }
        for item in list {
            guard let source = item.source.flatMap(ExtensionRules.Source.init(stored:)) else { continue }
            do {
                let (url, version) = try await newest(source)
                guard let version, UpdateRules.isNewer(version, than: item.version) else { continue }
                try await install(try await download(url), source: source)
            } catch {
                log("\(item.name) could not be updated: \(error.localizedDescription)")
            }
        }
        share()
    }

    /// iOS turns the list into a form of its own. Done once here, so that no website has to wait for it.
    private func makeAdRules(_ data: Data) async throws -> TimeInterval {
        let began = Date(), fm = FileManager.default
        let new = folder.appendingPathComponent(ExtensionRules.adRules + ".new", isDirectory: true)
        try? fm.removeItem(at: new)
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: new) }
        guard let store = WKContentRuleListStore(url: new) else { throw "td.ext.notOne".loc }
        let text = String(decoding: data, as: UTF8.self)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            store.compileContentRuleList(forIdentifier: ExtensionRules.adName, encodedContentRuleList: text) { _, error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        try? fm.removeItem(at: adRules)
        try fm.moveItem(at: new, to: adRules)
        try data.write(to: adsFile, options: .atomic)
        return Date().timeIntervalSince(began)
    }

    // MARK: giving each website its own

    /// Puts what is on for a website into its app. Only what changed is written. One that is open only gets
    /// what the person turned on or off, and loads its page again with it (SiteExtensions.look).
    func share() {
        guard !isSharing else {
            isSharingAgain = true
            return
        }
        let ads = adsVersion
        let work = DataManager.shared.model.apps.filter(Websites.isWebsite).map { app -> (URL, ExtensionRules.Chosen, Bool) in
            let id: String = app.appInfo.relativeBundlePath
            let items = Self.canRun ? list.filter { isOn($0.id, for: id) } : []
            return (URL(fileURLWithPath: app.appInfo.bundlePath()!).appendingPathComponent(ExtensionRules.place, isDirectory: true),
                    ExtensionRules.Chosen(ads: isOn(Self.ads, for: id) ? ads : nil,
                                          items: items.map { .init(id: $0.id, name: $0.name, version: $0.version) }),
                    UpdateManager.shared.isRunning(app))
        }
        guard !work.isEmpty else { return }
        isSharing = true
        let folder = folder
        Task { @MainActor in
            let done = await Task.detached { () -> [String] in
                work.compactMap { place, chosen, isOpen in
                    do {
                        return try Self.fill(place, with: chosen, from: folder, isOpen: isOpen)
                            ? "\(place.deletingLastPathComponent().lastPathComponent): ads \(chosen.ads ?? "off"), \(chosen.items.count) extensions\(isOpen ? ", while it is open" : "")" : nil
                    } catch {
                        return "\(place.deletingLastPathComponent().lastPathComponent) got nothing: \(error.localizedDescription)"
                    }
                }
            }.value
            done.forEach(log)
            isSharing = false
            if isSharingAgain {
                isSharingAgain = false
                share()
            }
        }
    }

    nonisolated private static func fill(_ place: URL, with chosen: ExtensionRules.Chosen, from folder: URL, isOpen: Bool) throws -> Bool {
        let fm = FileManager.default
        let file = place.appendingPathComponent(ExtensionRules.chosen)
        let before = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(ExtensionRules.Chosen.self, from: $0) }
        guard before != chosen else { return false }
        if isOpen, (before ?? .init(ads: nil, items: [])).isSameChoice(as: chosen) { return false }
        // made beside it and then swapped: a website never opens with half of it
        let new = place.deletingLastPathComponent().appendingPathComponent(ExtensionRules.place + ".new", isDirectory: true)
        try? fm.removeItem(at: new)
        try fm.createDirectory(at: new, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: new) }
        if chosen.ads != nil {
            for name in [ExtensionRules.ads, ExtensionRules.adRules] { try fm.copyItem(at: folder.appendingPathComponent(name), to: new.appendingPathComponent(name)) }
        }
        for item in chosen.items {
            let name = ExtensionRules.folder(item.id)
            try fm.copyItem(at: folder.appendingPathComponent(name), to: new.appendingPathComponent(name))
        }
        try JSONEncoder().encode(chosen).write(to: new.appendingPathComponent(ExtensionRules.chosen))
        try? fm.removeItem(at: place)
        try fm.moveItem(at: new, to: place)
        return true
    }

    private func log(_ message: String) { TandemLog.write("extensions: \(message)") }
}

/// The ad blocker and the extensions: for every website, or for one.
struct WebExtensionsView: View {
    /// Nil: for every website.
    var app: LCAppModel?
    @ObservedObject private var all = WebExtensions.shared
    @State private var link = ""
    @State private var isChoosing = false
    @State private var problem = ""

    private var id: String? { app?.appInfo.relativeBundlePath }

    private func isOn(_ item: String) -> Binding<Bool> {
        Binding(get: { all.isOn(item, for: id) }, set: { all.turn(item, on: $0, for: id) })
    }

    var body: some View {
        Form {
            Section {
                Toggle("td.ext.ads".loc, isOn: isOn(WebExtensions.ads))
                    .disabled(app != nil && !all.isOn(WebExtensions.ads, for: nil))
            } footer: {
                Text((app == nil ? "td.ext.ads.about" : "td.ext.ads.one").loc)
            }
            if !WebExtensions.canRun {
                Section { Text("td.ext.old".loc).foregroundStyle(.secondary) }
            } else {
                if !all.list.isEmpty {
                    Section {
                        ForEach(all.list) { item in
                            Toggle(isOn: isOn(item.id)) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                    Text(item.version).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(app != nil && !all.isOn(item.id, for: nil))
                            .swipeActions {
                                if app == nil {
                                    Button("td.ext.remove".loc, role: .destructive) { all.remove(item) }
                                }
                            }
                        }
                    } header: {
                        Text("td.ext.title".loc)
                    } footer: {
                        Text((app == nil ? "td.ext.list.about" : "td.ext.list.one").loc)
                    }
                }
                if app == nil {
                    addingPart
                } else {
                    Section { NavigationLink("td.ext.all".loc) { WebExtensionsView() } }
                }
            }
        }
        .navigationTitle((app == nil ? "td.ext.title" : "td.ext.forOne").loc)
        .navigationBarTitleDisplayMode(.inline)
        .betterFileImporter(isPresented: $isChoosing, types: ExtensionRules.endings.compactMap { UTType(filenameExtension: $0) }, multiple: false, callback: { files in
            guard let file = files.first else { return }
            attempt { try await all.add(file: file) }
        }, onDismiss: { isChoosing = false })
    }

    @ViewBuilder private var addingPart: some View {
        let offered = WebExtensions.known.filter { one in !all.list.contains { $0.id == one.source.stored } }
        if !offered.isEmpty {
            Section {
                ForEach(offered, id: \.name) { one in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(one.name)
                            Text(one.about.loc).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if all.adding == one.name {
                            ProgressView()
                        } else {
                            Button("td.ext.add".loc) { attempt { try await all.add(one.source, name: one.name) } }
                                .buttonStyle(.bordered)
                                .disabled(all.adding != nil)
                        }
                    }
                }
            } header: {
                Text("td.ext.known".loc)
            }
        }
        Section {
            HStack {
                TextField("td.ext.link".loc, text: $link)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(addLink)
                if all.adding != nil, !WebExtensions.known.contains(where: { $0.name == all.adding }) {
                    ProgressView()
                } else {
                    Button("td.ext.add".loc, action: addLink).disabled(link.isEmpty || all.adding != nil)
                }
            }
            Button("td.ext.file".loc) { isChoosing = true }.disabled(all.adding != nil)
        } header: {
            Text("td.ext.other".loc)
        } footer: {
            Text(problem.isEmpty ? "td.ext.other.about".loc : problem)
                .foregroundStyle(problem.isEmpty ? Color.secondary : Color.red)
        }
    }

    private func addLink() {
        guard !link.isEmpty else { return }
        guard let source = ExtensionRules.source(link) else {
            problem = "td.ext.badLink".loc
            return
        }
        attempt {
            try await all.add(source, name: link)
            link = ""
        }
    }

    private func attempt(_ work: @escaping @MainActor () async throws -> Void) {
        problem = ""
        Task { @MainActor in
            do { try await work() } catch { problem = error.localizedDescription }
        }
    }
}
