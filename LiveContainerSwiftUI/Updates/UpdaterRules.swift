//
//  UpdaterRules.swift
//  Tandem
//
//  When the updater is replaced, and when the person is warned that Tandem runs out. Foundation only, for ci/tests.
//

import Foundation

/// updater.json in Tandem's own repository.
struct UpdaterOffer: Codable, Equatable {
    /// Counts up. Tandem has the build of the one it came with in TDUpdater.plist.
    var build: Int
    var url: URL
    /// Of the zip, so a broken or exchanged download is never opened.
    var sha256: String
    /// The oldest Tandem it works in.
    var tandem: String?
    /// What it tells Apple at the sign-in, by the names of its own settings. Most of Apple's changes so far needed only this.
    var settings: [String: String]?
}

enum UpdaterRules {
    /// - inside: the build Tandem came with; copy: the one that took its place; 0 without one.
    /// - broken: a copy of this build didn't start.
    static func wants(_ offer: UpdaterOffer, inside: Int, copy: Int, broken: Int, tandem: String) -> Bool {
        guard offer.build > max(inside, copy), offer.build != broken, isFingerprint(offer.sha256), offer.url.scheme == "https" else { return false }
        guard let oldest = offer.tandem else { return true }
        return !UpdateRules.isNewer(oldest, than: tandem)
    }

    static func isFingerprint(_ text: String) -> Bool { text.count == 64 && text.allSatisfy(\.isHexDigit) }

    /// A copy no newer than what a new Tandem brought is of no use any more.
    static func isLeftOver(copy: Int, inside: Int) -> Bool { copy > 0 && copy <= inside }

    /// Only names of the updater's own settings, and nothing that could hold a line of its own in what is sent.
    static func settings(_ offer: UpdaterOffer) -> [String: String] {
        (offer.settings ?? [:]).filter { name, value in
            name.hasPrefix("customAnisette") && !value.isEmpty && value.count < 300 && !value.contains(where: \.isNewline)
        }
    }

    // MARK: running out

    /// The day Tandem stops opening, from the profile inside it: a signed file with a property list in it.
    static func end(ofProfile data: Data) -> Date? {
        guard let from = data.range(of: Data("<?xml".utf8)), let to = data.range(of: Data("</plist>".utf8), in: from.lowerBound..<data.endIndex) else { return nil }
        let list = try? PropertyListSerialization.propertyList(from: data.subdata(in: from.lowerBound..<to.upperBound), format: nil)
        return (list as? [String: Any])?["ExpirationDate"] as? Date
    }

    /// The same day as the updater wrote it down (its widget_data.json). A renewal on the phone puts a new profile into iOS and leaves the one
    /// inside Tandem as it was, so that one alone would warn of a day that no longer counts.
    static func end(ofRenewals data: Data, app: String = "com.kdt.livecontainer") -> Date? {
        struct Renewals: Decodable {
            struct App: Decodable { var bundleIdentifier: String; var expirationDate: Date }
            var allApps: [App]
        }
        return (try? JSONDecoder().decode(Renewals.self, from: data))?.allApps.first { $0.bundleIdentifier == app }?.expirationDate
    }

    /// Two days before, and once more on the last day. Nothing that is over already.
    static func warnings(end: Date, now: Date) -> [Date] {
        [end.addingTimeInterval(-48 * 3600), end.addingTimeInterval(-12 * 3600)].filter { $0 > now }
    }
}
