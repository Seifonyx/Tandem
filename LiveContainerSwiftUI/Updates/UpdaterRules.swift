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
    static func end(ofProfile data: Data) -> Date? { list(inProfile: data)?["ExpirationDate"] as? Date }

    private static func list(inProfile data: Data) -> [String: Any]? {
        guard let from = data.range(of: Data("<?xml".utf8)), let to = data.range(of: Data("</plist>".utf8), in: from.lowerBound..<data.endIndex) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data.subdata(in: from.lowerBound..<to.upperBound), format: nil)) as? [String: Any]
    }

    /// The same day as the updater wrote it down (its widget_data.json). A renewal on the phone puts a new profile into iOS and leaves the one
    /// inside Tandem as it was, so that one alone would warn of a day that no longer counts.
    static func end(ofRenewals data: Data, app: String = "com.kdt.livecontainer") -> Date? { dates(ofRenewals: data, app: app)?.end }

    static func dates(ofRenewals data: Data, app: String = "com.kdt.livecontainer") -> (made: Date?, end: Date)? {
        struct Renewals: Decodable {
            struct App: Decodable { var bundleIdentifier: String; var expirationDate: Date; var refreshedDate: Date? }
            var allApps: [App]
        }
        return (try? JSONDecoder().decode(Renewals.self, from: data))?.allApps.first { $0.bundleIdentifier == app }.map { ($0.refreshedDate, $0.expirationDate) }
    }

    /// When the profile was made: with each installation from a PC or by the updater.
    static func made(ofProfile data: Data) -> Date? { list(inProfile: data)?["CreationDate"] as? Date }

    /// Two days before, and once more on the last day. Nothing that is over already.
    static func warnings(end: Date, now: Date) -> [Date] {
        [end.addingTimeInterval(-48 * 3600), end.addingTimeInterval(-12 * 3600)].filter { $0 > now }
    }
}

/// How the renewals are going, for the line above the apps.
enum Renewal {
    enum State: Equatable {
        case good(last: Date, until: Date)
        /// Nothing failed, but only two days are left.
        case soon(until: Date)
        case failed(at: Date, why: String, until: Date)

        var isGood: Bool { if case .good = self { return true } else { return false } }
    }

    /// renewals.json, from the updater (ci/updater/TandemReport.swift).
    private struct Report: Decodable { var tried: Double; var isDone: Bool; var reason: String? }

    /// - profile: the one inside Tandem; renewals: the updater's widget_data.json. The later of the two counts.
    static func state(profile: Data?, renewals: Data?, report: Data?, now: Date) -> State? {
        let renewed = renewals.flatMap { UpdaterRules.dates(ofRenewals: $0) }
        let ends = [profile.flatMap(UpdaterRules.end(ofProfile:)), renewed?.end].compactMap { $0 }
        let made = [profile.flatMap(UpdaterRules.made(ofProfile:)), renewed?.made].compactMap { $0 }.filter { $0 <= now }
        guard let until = ends.max(), let last = made.max() else { return nil }
        if let report = report.flatMap({ try? JSONDecoder().decode(Report.self, from: $0) }), !report.isDone,
           // Tandem itself was renewed in the same go: it was another app that failed
           report.tried > last.timeIntervalSince1970 + 900 {
            return .failed(at: Date(timeIntervalSince1970: report.tried), why: report.reason ?? "?", until: until)
        }
        return until.timeIntervalSince(now) < 48 * 3600 ? .soon(until: until) : .good(last: last, until: until)
    }
}
