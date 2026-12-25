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
}

/// Where an installed app came from. The version is the source's own: the one inside the app can differ from it.
struct UpdateOrigin: Equatable {
    var source: String
    var name: String
    var version: String

    init(source: String, name: String, version: String) {
        self.source = source
        self.name = name
        self.version = version
    }

    init(_ entry: UpdateEntry) {
        self.init(source: entry.source, name: entry.name, version: entry.version)
    }

    init?(_ stored: [String: String]?) {
        guard let source = stored?["source"], let name = stored?["name"], let version = stored?["version"] else { return nil }
        self.init(source: source, name: name, version: version)
    }

    var stored: [String: String] { ["source": source, "name": name, "version": version] }
}

struct FoundUpdate: Equatable {
    var entry: UpdateEntry
    /// Only an app that came from this very source is updated by itself. Any other match is offered, never installed
    /// unasked: a source can carry a different build of the same app.
    var isAutomatic: Bool
}

enum UpdateRules {
    static func find(bundleID: String, version: String, origin: UpdateOrigin?, in entries: [UpdateEntry]) -> FoundUpdate? {
        let same = entries.filter { $0.bundleID == bundleID }
        if let origin {
            // some sources list several builds under one ID and even one name: then there is no telling which is meant
            let own = same.filter { $0.source == origin.source && $0.name == origin.name }
            guard own.count == 1, isNewer(own[0].version, than: origin.version) else { return nil }
            return FoundUpdate(entry: own[0], isAutomatic: true)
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
