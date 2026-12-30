
// MARK: - Tandem

import Foundation

/// The newest Tandem in its own list (altstore.json on GitHub). Foundation only, tried in ci/tests. Added by ci/updater/changes.py.
struct TandemOffer: Equatable
{
    var version: String
    var url: URL
    var size: Int64
    var sha256: String?

    static let list = URL(string: "https://raw.githubusercontent.com/Seifonyx/Tandem/main/altstore.json")!
    private static let app = "com.kdt.livecontainer", home = "https://github.com/Seifonyx/Tandem/releases/download/"

    private struct List: Decodable
    {
        struct App: Decodable { var bundleIdentifier: String; var versions: [Version] }
        struct Version: Decodable { var version: String; var downloadURL: String; var size: Int64?; var sha256: String? }
        var apps: [App]
    }

    /// Nil when the list has nothing newer than what is installed, or something that isn't Tandem's own release.
    init?(list data: Data, installed: String)
    {
        guard let list = try? JSONDecoder().decode(List.self, from: data), let app = list.apps.first(where: { $0.bundleIdentifier == Self.app }) else { return nil }
        guard let newest = app.versions.max(by: { Self.isNewer($1.version, than: $0.version) }), Self.isNewer(newest.version, than: installed) else { return nil }
        guard newest.downloadURL.hasPrefix(Self.home), !newest.downloadURL.contains(".."), let url = URL(string: newest.downloadURL), let size = newest.size, size > 0 else { return nil }
        self.version = newest.version
        self.url = url
        self.size = size
        self.sha256 = newest.sha256?.lowercased()
    }

    /// 4.10 is newer than 4.9, and 4.1.0 is the same as 4.1. What isn't a version is never newer.
    static func isNewer(_ one: String, than other: String) -> Bool
    {
        let parts = { (text: String) -> [Int]? in
            let numbers = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return numbers.contains(nil) ? nil : numbers.compactMap { $0 }
        }
        guard var a = parts(one), var b = parts(other) else { return false }
        while a.count < b.count { a.append(0) }
        while b.count < a.count { b.append(0) }
        return b.lexicographicallyPrecedes(a)
    }
}
