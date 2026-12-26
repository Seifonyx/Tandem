//
//  ExtensionRules.swift
//  Tandem
//
//  Browser extensions for websites: where one comes from and what its files say. Foundation only: it is in Tandem and in
//  ci/tests. What the website's own app needs too is at the end of SiteRules.swift.
//

import Foundation

extension ExtensionRules {
    // MARK: where from

    enum Source: Equatable {
        /// owner/name on GitHub: the newest release that has an extension in it.
        case github(String)
        /// The name of its page on addons.mozilla.org.
        case mozilla(String)
        case file(URL)

        /// Kept with the extension, to find newer versions. A single file has none.
        var stored: String? {
            switch self {
            case .github(let project): return "github:" + project
            case .mozilla(let name): return "mozilla:" + name
            case .file: return nil
            }
        }

        init?(stored: String) {
            if stored.hasPrefix("github:") {
                self = .github(String(stored.dropFirst(7)))
            } else if stored.hasPrefix("mozilla:") {
                self = .mozilla(String(stored.dropFirst(8)))
            } else {
                return nil
            }
        }
    }

    static let endings = ["zip", "xpi", "crx"]

    /// Nil for a link that leads to no extension, the Chrome Web Store's included: it gives them to Chrome only.
    static func source(_ link: String) -> Source? {
        guard let url = SiteRules.address(link), let host = url.host?.lowercased() else { return nil }
        if endings.contains(url.pathExtension.lowercased()) { return .file(url) }
        if let project = GitHubReleases.project(url.absoluteString) { return .github(project) }
        let parts = url.path.split(separator: "/").map(String.init)
        if host == "addons.mozilla.org", let place = parts.firstIndex(of: "addon"), parts.count > place + 1 { return .mozilla(parts[place + 1]) }
        return nil
    }

    /// Projects offer the same extension for several browsers. The one for Safari was made for this one.
    static func pick(_ files: [GitHubReleases.File]) -> GitHubReleases.File? {
        let known = files.filter { file in
            let name = file.name.lowercased()
            return endings.contains { name.hasSuffix("." + $0) } && !["thunderbird", "source", "symbols"].contains { name.contains($0) }
        }
        func rank(_ name: String) -> Int {
            let name = name.lowercased()
            return ["safari", "mv3", "chromium", "chrome", "edge", "firefox"].firstIndex { name.contains($0) } ?? 6
        }
        return known.min { rank($0.name) < rank($1.name) }
    }

    /// The version and file of an extension on addons.mozilla.org.
    static func mozilla(_ data: Data) -> (version: String, url: URL)? {
        guard let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any], page["type"] as? String == "extension",
              let now = page["current_version"] as? [String: Any], let version = now["version"] as? String,
              let link = (now["file"] as? [String: Any])?["url"] as? String, let url = URL(string: link), url.scheme == "https" else { return nil }
        return (version, url)
    }

    // MARK: the file

    /// Where the zip in a file starts: Chrome's kind has a signature in front. Nil when it is no extension at all.
    static func zipStart(_ data: Data) -> Int? {
        let head = [UInt8](data.prefix(16))
        guard head.count == 16 else { return nil }
        if head.starts(with: [0x50, 0x4b, 3, 4]) { return 0 }
        guard head.starts(with: Array("Cr24".utf8)) else { return nil }
        func number(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(head[at + $1]) << (8 * $1) } }
        let start = number(4) == 2 ? 16 + number(8) + number(12) : 12 + number(8)
        return start < data.count ? start : nil
    }

    /// The names in a zip, from the list at its end. Nil when one of them would be written outside its folder, or is a link to
    /// somewhere else: these files come from anywhere.
    static func safeNames(inZip data: Data) -> [String]? {
        let bytes = [UInt8](data)
        func number(_ at: Int, _ size: Int) -> Int { at + size <= bytes.count ? (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } : 0 }
        guard bytes.count >= 22, let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 66_000), by: -1)
            .first(where: { number($0, 4) == 0x06054b50 }) else { return nil }
        var names: [String] = [], at = number(end + 16, 4)
        for _ in 0..<number(end + 10, 2) {
            let length = number(at + 28, 2)
            guard number(at, 4) == 0x02014b50, at + 46 + length <= bytes.count else { return nil }
            let name = String(decoding: bytes[(at + 46)..<(at + 46 + length)], as: UTF8.self)
            let isLink = number(at + 38, 4) >> 28 == 0xA
            guard !isLink, !name.hasPrefix("/"), !name.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..") else { return nil }
            names.append(name)
            at += 46 + length + number(at + 30, 2) + number(at + 32, 2)
        }
        return names.isEmpty ? nil : names
    }

    struct Manifest: Equatable {
        var name: String
        var version: String
        var language: String?
    }

    /// Nil for something else than an extension, like a theme.
    static func manifest(_ data: Data) -> Manifest? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["theme"] == nil,
              json["manifest_version"] is Int, let name = json["name"] as? String, let version = json["version"] as? String else { return nil }
        return Manifest(name: name, version: version, language: json["default_locale"] as? String)
    }

    /// "__MSG_extName__" stands for a text in _locales/<language>/messages.json.
    static func name(_ name: String, messages: Data?) -> String {
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__"), name.count > 8 else { return name }
        let key = name.dropFirst(6).dropLast(2).lowercased()
        let texts = messages.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return texts.first { $0.key.lowercased() == key }.flatMap { ($0.value as? [String: Any])?["message"] as? String } ?? String(key)
    }

    /// iOS refuses an extension whose background part never rests. Older ones for Firefox are written that way, and most of
    /// them work when it does rest. Nil when nothing has to change.
    static func restful(_ data: Data) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], json["manifest_version"] as? Int == 2,
              var background = json["background"] as? [String: Any], background["persistent"] as? Bool != false else { return nil }
        background["persistent"] = false
        json["background"] = background
        return try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    // MARK: advertisements

    /// EasyList, in the form iOS takes, made by Adblock Plus.
    static let adList = URL(string: "https://easylist-downloads.adblockplus.org/easylist_content_blocker.json")!

    /// A list of rules, and not an error page. iOS takes 150,000 at most.
    static func isAdList(_ data: Data) -> Bool {
        guard let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return false }
        return rules.count > 1000 && rules.count < 150_000 && rules.prefix(50).allSatisfy { $0["trigger"] != nil && $0["action"] != nil }
    }
}
