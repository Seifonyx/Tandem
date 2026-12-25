//
//  GitHubReleases.swift
//  Tandem
//
//  An app's updates from a project on GitHub: a whole app, or only the files of it that change. Foundation only, so
//  ci/tests can run it on a Mac.
//

import Foundation

enum GitHubReleases {
    struct File: Equatable {
        var name: String
        var url: URL
    }

    struct Release: Equatable {
        var version: String
        /// Marked as a pre-release: not meant for everyone yet.
        var isTest: Bool
        var files: [File]
    }

    enum Content: Equatable {
        case app(URL)
        /// Replace the app's files of the same names.
        case files([String: URL])
    }

    // MARK: links

    /// "Seifonyx/TagLens" for any link into that project. Nil for other links.
    static func project(_ link: String) -> String? {
        var text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host?.lowercased(), host == "github.com" || host == "www.github.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        let name = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        return name.isEmpty ? nil : "\(parts[0])/\(name)"
    }

    /// The version a file was downloaded from: github.com/owner/project/releases/download/v1.2/App.ipa is 1.2.
    static func version(ofDownload url: URL) -> String? {
        let parts = url.path.split(separator: "/").map(String.init)
        guard project(url.absoluteString) != nil, parts.count >= 6, parts[2] == "releases", parts[3] == "download" else { return nil }
        return version(of: parts[4])
    }

    /// The number in a release's name: 0.12.1 of native-ios-v0.12.1, 16 of build-16. Nil for one like "latest".
    static func version(of tag: String) -> String? {
        guard let start = tag.firstIndex(where: { $0.isASCII && $0.isNumber }) else { return nil }
        return String(tag[start...])
    }

    static func list(_ project: String) -> URL? { URL(string: "https://api.github.com/repos/\(project)/releases?per_page=30") }

    // MARK: releases

    static func read(_ data: Data) -> [Release]? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return list.compactMap { item in
            guard item["draft"] as? Bool != true, let tag = item["tag_name"] as? String, let version = version(of: tag) else { return nil }
            let files = (item["assets"] as? [[String: Any]] ?? []).compactMap { asset -> File? in
                guard let name = asset["name"] as? String, let link = asset["browser_download_url"] as? String, let url = URL(string: link),
                      url.scheme == "https" else { return nil }
                return File(name: name, url: url)
            }
            return Release(version: version, isTest: item["prerelease"] as? Bool ?? false, files: files)
        }
    }

    /// The newest release that has something for this app.
    /// - libraries: the names of the .dylib files the app has.
    static func newest(_ releases: [Release], testBuilds: Bool, app: String, libraries: Set<String>) -> (version: String, content: Content)? {
        var best: (version: String, content: Content)?
        for release in releases where testBuilds || !release.isTest {
            guard let content = content(of: release, app: app, libraries: libraries) else { continue }
            if let best, !UpdateRules.isNewer(release.version, than: best.version) { continue }
            best = (release.version, content)
        }
        return best
    }

    static func content(of release: Release, app: String, libraries: Set<String>) -> Content? {
        let apps = release.files.filter { $0.name.lowercased().hasSuffix(".ipa") }
        if apps.count == 1 { return .app(apps[0].url) }
        if apps.count > 1 {
            // several builds: only when the name leaves no doubt
            let own = apps.filter { $0.name.lowercased().dropLast(4) == app.lowercased() }
            return own.count == 1 ? .app(own[0].url) : nil
        }
        let own = release.files.filter { $0.name.hasSuffix(".dylib") && libraries.contains($0.name) }
        guard !own.isEmpty else { return nil }
        return .files(Dictionary(own.map { ($0.name, $0.url) }, uniquingKeysWith: { first, _ in first }))
    }

    /// Which release an installed app is, for one that came as a file.
    /// - versions: the app's own version and build number.
    /// - libraries: its files, when the releases have only those: the version stands in one of them as a word.
    static func installed(_ releases: [Release], versions: [String], libraries: [Data]) -> Release? {
        releases.sorted { UpdateRules.isNewer($0.version, than: $1.version) }.first { release in
            let word = Data([0]) + Data(release.version.utf8) + Data([0])
            return versions.contains(release.version) || libraries.contains { $0.range(of: word) != nil }
        }
    }

    /// Code for an iPhone, and not an error page.
    static func isLibrary(_ data: Data) -> Bool {
        data.count > 16 * 1024 && [[0xcf, 0xfa, 0xed, 0xfe], [0xca, 0xfe, 0xba, 0xbe], [0xca, 0xfe, 0xba, 0xbf]].contains(Array(data.prefix(4)))
    }
}
