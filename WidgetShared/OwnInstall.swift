//
//  OwnInstall.swift
//  Tandem
//
//  iOS closes Tandem to replace it, so nothing in it can see the end. The updater writes down that it began
//  (ci/updater/TandemProgress.swift), and whoever runs first afterwards, Tandem or its widget, can tell how it ended: every
//  installation lies in a folder with a new name.
//

import Foundation

struct OwnInstall: Codable, Equatable {
    enum Outcome: Equatable { case running, done(String), failed(String) }

    /// The one that was being installed.
    var version: String
    /// The folder of the one that began it.
    var place: String
    /// Seconds since 1970.
    var at: Double
    /// The widget has said so already.
    var isTold: Bool?

    /// In the folder of the app group.
    static let file = "TandemUpdater/installing.json"
    static let notifications = ["td.install", "td.install.check"]

    /// The name iOS gave the folder: "ABC" in …/Application/ABC/LiveContainer.app/PlugIns/TandemWidget.appex.
    static func place(of path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        guard let app = parts.firstIndex(where: { $0.hasSuffix(".app") }), app > 0 else { return nil }
        return parts[app - 1]
    }

    /// iOS needs less than a minute. Nil for one so old that nobody waits for it any more, unless it did arrive.
    func outcome(here: String, running: String, now: Date) -> Outcome? {
        if here != place { return .done(running) }
        let waited = now.timeIntervalSince1970 - at
        if waited < 0 || waited > 7 * 86400 { return nil }
        return waited < 180 ? .running : .failed(version)
    }

    static func read(in group: URL) -> OwnInstall? {
        (try? Data(contentsOf: group.appendingPathComponent(file))).flatMap { try? JSONDecoder().decode(OwnInstall.self, from: $0) }
    }

    func write(in group: URL) { try? JSONEncoder().encode(self).write(to: group.appendingPathComponent(Self.file), options: .atomic) }

    static func forget(in group: URL) { try? FileManager.default.removeItem(at: group.appendingPathComponent(file)) }
}
