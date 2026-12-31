//
//  SiteRules.swift
//  Tandem
//
//  What a website's address, page and links mean. Foundation only: it is in Tandem, in the website app itself
//  (WebsiteApp) and in ci/tests.
//

import Foundation

enum SiteRules {
    // MARK: what WebKit leaves behind

    /// Where WebKit keeps what it made of the rules of extensions, in a website's own storage.
    static let ruleLists = "Library/WebKit/WebExtensions/Default"

    /// WebKit writes the rules of an ad blocker into "ContentRuleListAbC123" and gives the file its real name at the end. When the website is closed
    /// before that, the file stays for good: 400 MB in 4 days on the owner's phone (31 December 2026).
    static func isCutOff(_ name: String) -> Bool {
        let start = "ContentRuleList"
        return name.hasPrefix(start) && name.count == start.count + 6 && name.dropFirst(start.count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    // MARK: addresses

    /// What was typed or pasted, as an address. Nil when it can't be one.
    static func address(_ typed: String) -> URL? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return url
    }

    /// The part of a host that belongs to one owner: miruro.tv for www.miruro.tv, bbc.co.uk for news.bbc.co.uk.
    static func site(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2, labels.contains(where: { Int($0) == nil }) else { return host.lowercased() }
        let shared: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "ne", "or", "go"]
        let isCountry = labels[labels.count - 1].count == 2 && shared.contains(labels[labels.count - 2])
        return labels.suffix(isCountry ? 3 : 2).joined(separator: ".")
    }

    static func isSameSite(_ one: URL?, _ other: URL?) -> Bool {
        guard let one = one?.host, let other = other?.host else { return false }
        return site(of: one) == site(of: other)
    }

    /// The name a download gets on the phone. A website can suggest anything, also one that leads somewhere else.
    static func fileName(_ suggested: String) -> String {
        let name = String(suggested.map { "/\\:\0".contains($0) || $0.isNewline ? "-" : $0 }).trimmingCharacters(in: .whitespaces)
        // a hidden file would be gone for the person, and too long a name can't be written
        let seen = String(name.drop { $0 == "." })
        guard !seen.isEmpty else { return "Download" }
        guard seen.utf8.count > 200 else { return seen }
        let ending = (seen as NSString).pathExtension
        return String(seen.prefix(60)) + (ending.isEmpty || ending.utf8.count > 10 ? "" : "." + ending)
    }

    /// Something to save, and not a page.
    static func isFile(_ type: String?) -> Bool {
        guard let type = type?.lowercased() else { return false }
        return type == "application/pdf" || ["image/", "audio/", "video/"].contains { type.hasPrefix($0) }
    }

    /// The same website always gets the same ID, so adding it again replaces it and keeps what it had saved.
    static let bundlePrefix = "io.github.seifonyx.tandem.site."

    static func bundleID(for url: URL) -> String {
        var host = (url.host ?? "site").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let allowed = host.unicodeScalars.map { scalar -> Character in
            let isPlain = scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-")
            return isPlain ? Character(scalar) : "-"
        }
        return bundlePrefix + String(allowed)
    }

    // MARK: links

    enum Way: Equatable {
        /// Goes on in the website's own app.
        case here
        /// Opens in Safari, or in the app the address belongs to.
        case outside
        /// The page did it by itself, without a link that was tapped. Nearly always an advertisement.
        case never
    }

    /// Where a page that wants to go somewhere may go.
    /// - isTapped: a link was tapped, and not merely forwarded from one that stayed here.
    static func way(to url: URL, from page: URL?, start: URL, isTapped: Bool, isNewWindow: Bool) -> Way {
        guard ["http", "https", "about", "blob", "data"].contains(url.scheme?.lowercased() ?? "") else { return isTapped ? .outside : .never }
        if url.host == nil || isSameSite(url, start) || isSameSite(url, page) || isSignIn(url) { return .here }
        if isTapped { return .outside }
        // signing in goes through other sites and comes back
        return isNewWindow ? .never : .here
    }

    /// Windows for signing in have to stay connected to the page that opened them.
    static func isSignIn(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        if ["accounts.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com", "id.twitch.tv"].contains(host) { return true }
        let words: Set<String> = ["oauth", "oauth2", "authorize", "openid", "sso", "login", "signin", "sign-in"]
        return url.path.lowercased().split(separator: "/").contains { words.contains(String($0)) }
    }

    // MARK: the page

    struct Page: Equatable {
        var name: String
        /// Best first.
        var icons: [URL]
        var manifest: URL?
        /// The colour the site has around it: red, green and blue, 0 to 1.
        var color: [Double]?
    }

    static func read(_ html: String, at url: URL) -> Page {
        var names: [String: String] = [:]
        var icons: [(size: Int, url: URL)] = []
        var smallIcons: [(size: Int, url: URL)] = []
        var manifest: URL?
        for tag in matches("<(?:meta|link)\\b[^>]*>", in: html) {
            let values = attributes(of: tag[0])
            if let content = values["content"], let key = (values["name"] ?? values["property"])?.lowercased() {
                if names[key] == nil { names[key] = content }
            }
            guard let rel = values["rel"]?.lowercased(), let href = values["href"], let target = URL(string: href, relativeTo: url)?.absoluteURL else { continue }
            let size = (values["sizes"]?.lowercased().split(separator: "x").first).flatMap { Int($0) }
            if rel.hasPrefix("apple-touch-icon") {
                icons.append((size ?? 180, target))
            } else if rel == "manifest" {
                manifest = target
            } else if rel.split(separator: " ").contains("icon"), let size, size >= 64, target.pathExtension.lowercased() != "svg" {
                smallIcons.append((size, target))
            }
        }
        let title = matches("<title[^>]*>([^<]*)</title>", in: html).first?.last
        let host = site(of: url.host ?? "")
        let candidates = [names["apple-mobile-web-app-title"], names["application-name"], names["og:site_name"], title.map(firstPart)]
        let name = candidates.compactMap { $0.map(plain) }.first { !$0.isEmpty } ?? host
        let ordered = icons.sorted { $0.size > $1.size } + smallIcons.sorted { $0.size > $1.size }
        return Page(name: String(name.prefix(30)), icons: ordered.map(\.url), manifest: manifest,
                    color: names["theme-color"].flatMap(color))
    }

    /// "#080808" or "#fff". Other ways to write a colour aren't worth reading here.
    static func color(_ text: String) -> [Double]? {
        var digits = text.trimmingCharacters(in: .whitespaces)
        guard digits.hasPrefix("#") else { return nil }
        digits.removeFirst()
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        return [value >> 16, value >> 8 & 255, value & 255].map { Double($0) / 255 }
    }

    static func brightness(_ color: [Double]) -> Double {
        color.count == 3 ? 0.299 * color[0] + 0.587 * color[1] + 0.114 * color[2] : 1
    }

    /// What goes behind a see-through icon, so that it can be seen: a white logo on white is nothing at all.
    static func backdrop(logo: Double, site: [Double]?) -> [Double] {
        if let site, abs(brightness(site) - logo) > 0.4 { return site }
        return logo > 0.6 ? [0.07, 0.08, 0.1] : [1, 1, 1]
    }

    /// The icons a manifest lists, best first.
    static func icons(inManifest data: Data, at url: URL) -> [URL] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = json["icons"] as? [[String: Any]] else { return [] }
        let found = list.compactMap { icon -> (size: Int, url: URL)? in
            guard let source = icon["src"] as? String, let target = URL(string: source, relativeTo: url)?.absoluteURL,
                  target.pathExtension.lowercased() != "svg", icon["purpose"] as? String != "monochrome" else { return nil }
            let size = ((icon["sizes"] as? String)?.lowercased().split(separator: "x").first).flatMap { Int($0) } ?? 0
            return size > 1024 ? nil : (size, target)
        }
        return found.sorted { $0.size > $1.size }.map(\.url)
    }

    /// "Miruro · Watch Anime" is called Miruro.
    private static func firstPart(_ title: String) -> String {
        var part = title
        for separator in [" | ", " · ", " - ", " – ", " — ", ": ", " &middot; ", " &#8211; "] {
            if let range = part.range(of: separator) { part = String(part[..<range.lowerBound]) }
        }
        return part
    }

    private static func plain(_ text: String) -> String {
        var text = text
        for (code, sign) in ["&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&nbsp;": " ", "&amp;": "&"] {
            text = text.replacingOccurrences(of: code, with: sign)
        }
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func attributes(of tag: String) -> [String: String] {
        var found: [String: String] = [:]
        for part in matches("([a-zA-Z:-]+)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))", in: tag) {
            found[part[1].lowercased()] = part[2...].first { !$0.isEmpty } ?? ""
        }
        return found
    }

    /// Every match, with its groups; a group that isn't there is empty.
    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
        }
    }
}

/// What Tandem leaves in a website's app for it (WebExtensions.swift), and the app reads (WebsiteApp/Extensions.swift).
enum ExtensionRules {
    /// set.json
    struct Chosen: Codable, Equatable {
        struct Item: Codable, Equatable {
            var id: String
            var name: String
            var version: String
        }
        /// Which list of advertisements it got. Nil: the ad blocker is off.
        var ads: String?
        var items: [Item]

        /// The same things are on, only newer or older ones. The person changed nothing then, so an open website is left alone.
        func isSameChoice(as other: Chosen) -> Bool {
            (ads == nil) == (other.ads == nil) && items.map(\.id) == other.items.map(\.id)
        }
    }

    /// The list as it was downloaded is ads.json, and the folder adRules has it the way iOS reads it.
    static let place = "TandemExtensions", chosen = "set.json", ads = "ads.json", adRules = "AdRules", adName = "ads"

    /// Advertisements that take every tap come from addresses that change every few weeks, so a list is always behind. The name of
    /// the script stays. Kept beside the list, and on and off with it.
    static let tapAdName = "tap-ads"
    static let tapAds = #"[{"trigger":{"url-filter":"^https?://[^/]+/tag\\.min\\.js","resource-type":["script"],"load-type":["third-party"]},"action":{"type":"block"}}]"#

    /// An extension's manifest.json, with its background part as a page that rests: the only kind that runs in an app. One made as
    /// a service worker is never started there (seen on the simulator, 26 December 2026), and iOS refuses one that never rests.
    /// Nil when nothing has to change.
    static func adapted(_ manifest: Data) -> Data? {
        guard var json = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
              var background = json["background"] as? [String: Any] else { return nil }
        if let worker = background["service_worker"] as? String {
            if background["scripts"] == nil, background["page"] == nil { background["scripts"] = [worker] }
            background["service_worker"] = nil
            background["preferred_environment"] = nil
        } else if background["persistent"] as? Bool == false {
            return nil
        }
        background["persistent"] = false
        json["background"] = background
        return try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }

    /// EasyList hides 15,000 things on every page, each with a rule of its own for the same addresses. iOS makes one rule of
    /// those, and with that many in it the later ones hid nothing (seen on the simulator, 26 December 2026). Here they are put into
    /// groups, each for the same addresses said in another way, so that iOS leaves them apart. The order stays: exceptions count
    /// for what is before them. Unusual ones go in small groups, because iOS drops a whole group for one it can't read.
    static func grouped(_ list: Data) -> Data? {
        guard let rules = try? JSONSerialization.jsonObject(with: list) as? [[String: Any]] else { return nil }
        let everywhere = "^https?://"
        let signs = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.#").inverted
        let ways = ["^h", "^ht", "^htt", "^http", "^https?", "^https?:", "^https?:/"] + (1...5).map { everywhere + String(repeating: ".", count: $0) }
        var made: [[String: Any]] = [], usual: [String] = [], unusual: [String] = [], way = 0
        func write(_ selectors: [String], in size: Int) {
            for start in stride(from: 0, to: selectors.count, by: size) {
                let group = selectors[start..<min(start + size, selectors.count)].joined(separator: ",")
                made.append(["trigger": ["url-filter": ways[way % ways.count]], "action": ["type": "css-display-none", "selector": group]])
                way += 1
            }
        }
        func flush() {
            write(usual, in: 2000)
            write(unusual, in: 100)
            usual = []
            unusual = []
        }
        for rule in rules {
            if let trigger = rule["trigger"] as? [String: Any], trigger.count == 1, trigger["url-filter"] as? String == everywhere,
               let action = rule["action"] as? [String: Any], action["type"] as? String == "css-display-none", let selector = action["selector"] as? String {
                if selector.rangeOfCharacter(from: signs) == nil { usual.append(selector) } else { unusual.append(selector) }
            } else {
                flush()
                made.append(rule)
            }
        }
        flush()
        return try? JSONSerialization.data(withJSONObject: made)
    }

    /// A name for an extension's folder.
    static func folder(_ id: String) -> String {
        String(id.lowercased().unicodeScalars.map { ("a"..."z").contains($0) || ("0"..."9").contains($0) ? Character($0) : "-" }.prefix(80))
    }
}
