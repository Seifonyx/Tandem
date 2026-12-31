//
//  UpdateRules.swift
//  Tandem
//
//  Which app gets which update, and how its files are swapped. Foundation only, so ci/tests can run it on a Mac.
//

import Foundation

/// One app's newest version in one source.
struct UpdateEntry: Equatable {
    var source: String
    var sourceName: String
    var name: String
    var bundleID: String
    var version: String
    var url: URL
    /// Not a whole app, only these of its files.
    var files: [String: URL] = [:]
}

/// A source of apps as AltStore reads it. LiveContainer's own reader is in its Sources add-on since 3.8.18, which can be switched off.
struct SourceList {
    var name: String
    /// The newest version of each app. One that can't be read is left out and spoils none of the others.
    var apps: [UpdateEntry]

    private struct Loose<Value: Decodable>: Decodable {
        var value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }
    private struct File: Decodable {
        var name: String?
        var apps: [Loose<App>]?
    }
    private struct App: Decodable {
        var name: String
        var bundleIdentifier: String
        var versions: [Loose<Version>]?
        // old sources have only the newest, without a list
        var version: String?
        var downloadURL: String?
    }
    private struct Version: Decodable {
        var version: String
        var downloadURL: String
    }

    init?(_ data: Data, from source: URL) {
        guard let file = try? JSONDecoder().decode(File.self, from: data), let name = file.name else { return nil }
        self.name = name
        apps = (file.apps ?? []).compactMap(\.value).compactMap { app in
            let old = app.version.flatMap { version in app.downloadURL.map { Version(version: version, downloadURL: $0) } }
            // the newest stands first
            for version in (app.versions ?? []).compactMap(\.value) + [old].compactMap({ $0 }) {
                guard let url = Self.link(version.downloadURL, in: source) else { continue }
                return UpdateEntry(source: source.absoluteString, sourceName: name, name: app.name, bundleID: app.bundleIdentifier, version: version.version, url: url)
            }
            return nil
        }
    }

    private static func link(_ text: String, in source: URL) -> URL? {
        guard !text.isEmpty, let url = URL(string: text) else { return nil }
        return url.scheme != nil ? url : URL(string: text, relativeTo: source)?.absoluteURL
    }
}

/// Where an installed app came from. The version is the source's own: the one inside the app can differ from it.
struct UpdateOrigin: Equatable {
    var source: String
    var name: String
    var version: String
    /// Also versions that aren't meant for everyone yet.
    var testBuilds = false

    private static let gitHub = "github:"
    /// The project on GitHub, when it comes from one.
    var project: String? { source.hasPrefix(Self.gitHub) ? String(source.dropFirst(Self.gitHub.count)) : nil }

    init(source: String, name: String, version: String, testBuilds: Bool = false) {
        self.source = source
        self.name = name
        self.version = version
        self.testBuilds = testBuilds
    }

    static let unknown = "0"

    /// Unknown when it can't be told which version is installed: then the newest is offered, and from there on it is known.
    init(project: String, version: String = UpdateOrigin.unknown, testBuilds: Bool = false) {
        self.init(source: Self.gitHub + project, name: project, version: version, testBuilds: testBuilds)
    }

    /// An app downloaded from a release on GitHub.
    init?(download url: URL) {
        guard let project = GitHubReleases.project(url.absoluteString), let version = GitHubReleases.version(ofDownload: url) else { return nil }
        self.init(project: project, version: version)
    }

    /// - after: what the app came from until now.
    init(_ entry: UpdateEntry, after old: UpdateOrigin? = nil) {
        self.init(source: entry.source, name: entry.name, version: entry.version, testBuilds: old?.testBuilds ?? false)
    }

    init?(_ stored: [String: String]?) {
        guard let source = stored?["source"], let name = stored?["name"], let version = stored?["version"] else { return nil }
        self.init(source: source, name: name, version: version, testBuilds: stored?["testBuilds"] == "yes")
    }

    var stored: [String: String] {
        var stored = ["source": source, "name": name, "version": version]
        if testBuilds { stored["testBuilds"] = "yes" }
        return stored
    }
}

struct FoundUpdate: Equatable {
    var entry: UpdateEntry
    /// Only an app that came from this very source is updated by itself. Any other match is offered, never installed
    /// unasked: a source can carry a different build of the same app. The same goes for one of an unknown version: it may be
    /// the newer one.
    var isAutomatic: Bool
}

enum UpdateRules {
    static func find(bundleID: String, version: String, origin: UpdateOrigin?, in entries: [UpdateEntry]) -> FoundUpdate? {
        let same = entries.filter { $0.bundleID == bundleID }
        if let origin {
            // some sources list several builds under one ID and even one name: then there is no telling which is meant
            let own = same.filter { $0.source == origin.source && $0.name == origin.name }
            guard own.count == 1, isNewer(own[0].version, than: origin.version) else { return nil }
            return FoundUpdate(entry: own[0], isAutomatic: origin.version != UpdateOrigin.unknown)
        }
        guard same.count == 1, isNewer(same[0].version, than: version) else { return nil }
        return FoundUpdate(entry: same[0], isAutomatic: false)
    }

    /// A newer Tandem in Tandem's own source.
    static func own(_ version: String, in entries: [UpdateEntry]) -> UpdateEntry? {
        entries.first { $0.bundleID == "com.kdt.livecontainer" && isNewer($0.version, than: version) }
    }

    /// The link that makes AltStore or SideStore install an .ipa. `format` is theirs, with %@ for the address.
    static func storeLink(_ ipa: URL, format: String) -> URL? {
        guard let address = ipa.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: format.replacingOccurrences(of: "%@", with: address))
    }

    /// An update that is in place.
    struct Done: Equatable {
        var name: String
        var version: String
    }

    static func list(_ done: [Done]) -> String {
        done.map { "\($0.name) \($0.version)" }.joined(separator: ", ")
    }

    static func isNewer(_ version: String, than other: String) -> Bool {
        let a = parts(version), b = parts(other)
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : "0", right = index < b.count ? b[index] : "0"
            if left == right { continue }
            switch (Int(left), Int(right)) {
            case let (l?, r?):
                if l != r { return l > r }
            // 1.0-beta comes before 1.0
            case (nil, _?): return false
            case (_?, nil): return true
            default: return left.compare(right, options: .numeric) == .orderedDescending
            }
        }
        return false
    }

    private static func parts(_ version: String) -> [String] {
        var text = version.lowercased()
        if text.hasPrefix("v") { text.removeFirst() }
        return text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// Keeps the installed copy of an app until its update has proved itself.
enum UpdateFiles {
    static let suffix = ".tandem-old"

    static func setAside(_ app: URL) throws -> URL {
        let old = URL(fileURLWithPath: app.path + suffix)
        if FileManager.default.fileExists(atPath: old.path) { try FileManager.default.removeItem(at: old) }
        try FileManager.default.moveItem(at: app, to: old)
        return old
    }

    static func putBack(_ old: URL) throws {
        let app = URL(fileURLWithPath: String(old.path.dropLast(suffix.count)))
        if FileManager.default.fileExists(atPath: app.path) { try FileManager.default.removeItem(at: app) }
        try FileManager.default.moveItem(at: old, to: app)
    }

    /// At the start: a copy still set aside means that Tandem was closed in the middle of that update. Returns the
    /// names of the apps put back.
    static func recover(in folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(suffix) }.filter {
            (try? putBack(folder.appendingPathComponent($0))) != nil
        }.map { String($0.dropLast(suffix.count)) }
    }
}
