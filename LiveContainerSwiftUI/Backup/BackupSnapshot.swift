//
//  BackupSnapshot.swift
//  Tandem
//
//  For backups that make themselves: a copy of every app and its data, taken while Tandem is used. iOS copies a file without copying
//  what is in it until one of the two changes, so it takes moments and hardly any room. An app that wrote something meanwhile is copied
//  again later: each copy is what iOS would find if it ended the app at that moment, which every app has to be able to live with.
//  Foundation only, for ci/tests.
//

import Foundation

enum BackupPlan {
    static let every: TimeInterval = 7 * 86400
    /// How many backups that made themselves stay in the folder.
    static let keeps = 2
    /// After one that didn't work.
    private static let again: TimeInterval = 6 * 3600
    /// Copies that never became a backup are too old by then.
    static let copiesLast: TimeInterval = 3 * 86400

    static func isDue(last: Date?, failed: Date?, now: Date) -> Bool {
        // a clock that was put back must not stop them for good
        if let failed, failed <= now, now.timeIntervalSince(failed) < again { return false }
        guard let last, last <= now else { return true }
        return now.timeIntervalSince(last) >= every
    }

    /// "Tandem automatic 2027-01-03", and with a number when there is one of that day.
    static func name(_ day: String, ending: String, isTaken: (String) -> Bool) -> String {
        let name = "Tandem automatic \(day)"
        if !isTaken("\(name).\(ending)") { return "\(name).\(ending)" }
        return (2...).lazy.map { "\(name) \($0).\(ending)" }.first { !isTaken($0) }!
    }

    /// Those that go once a new one is safely there. Only names Tandem wrote down itself, oldest first.
    static func old(_ made: [String]) -> [String] { Array(made.dropLast(keeps)) }
}

/// Used by one task at a time.
final class BackupSnapshot {
    /// The copies are in "home" and "group" inside it, and "lists" says for each what it is made of.
    let folder: URL
    let places: BackupPlaces
    private(set) var copied: Set<String> = []
    private struct List: Codable { var unit: String; var entries: [BackupEntry] }
    private var lists: URL { folder.appendingPathComponent("lists", isDirectory: true) }

    var copies: BackupPlaces {
        BackupPlaces(home: folder.appendingPathComponent("home", isDirectory: true),
                     group: places.group == nil ? nil : folder.appendingPathComponent("group", isDirectory: true))
    }

    /// Goes on with what is there from before.
    init(folder: URL, places: BackupPlaces) {
        self.folder = folder
        self.places = places
        copied = Set(read().map(\.unit))
    }

    private func read() -> [List] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: lists.path)) ?? []
        return names.compactMap { name in (try? Data(contentsOf: lists.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(List.self, from: $0) } }
    }

    /// Every app, the data of every app and every folder of tweaks there is now, and isn't copied yet.
    func left() -> [String] { BackupFiles.units(places).filter { !copied.contains($0) } }

    enum Outcome: Equatable {
        case copied
        /// This file was written meanwhile, or came or went.
        case busy(String)
    }

    func copy(_ unit: String) throws -> Outcome {
        guard let target = copies.url(unit) else { return .copied }
        let fm = FileManager.default
        let before = try BackupFiles.list(unit, places)
        try? fm.removeItem(at: target)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        var fault: Error?
        do {
            for entry in before {
                try Task.checkCancellation()
                guard let from = places.url(entry.path), let to = copies.url(entry.path) else { continue }
                switch entry.kind {
                case .folder: try fm.createDirectory(at: to, withIntermediateDirectories: true)
                case .file: try fm.copyItem(at: from, to: to)
                default: break // where a link leads is in its entry
                }
            }
        } catch let error as CancellationError {
            throw error
        } catch { fault = error }
        let after = try BackupFiles.list(unit, places)
        guard Self.withoutDates(after) == Self.withoutDates(before) else {
            try? fm.removeItem(at: target)
            return .busy(Self.difference(before, after))
        }
        if let fault { throw fault }
        try fm.createDirectory(at: lists, withIntermediateDirectories: true)
        try JSONEncoder().encode(List(unit: unit, entries: before)).write(to: lists.appendingPathComponent(UUID().uuidString), options: .atomic)
        copied.insert(unit)
        return .copied
    }

    /// A folder's date also changes with what is left out of a backup, such as in tmp. What came or went in it is seen anyway.
    private static func withoutDates(_ entries: [BackupEntry]) -> [BackupEntry] {
        entries.map {
            var entry = $0
            if entry.kind == .folder { entry.changed = nil }
            return entry
        }
    }

    private static func difference(_ before: [BackupEntry], _ after: [BackupEntry]) -> String {
        let then = Dictionary(before.map { ($0.path, $0) }, uniquingKeysWith: { $1 }), now = Dictionary(after.map { ($0.path, $0) }, uniquingKeysWith: { $1 })
        return after.first { then[$0.path] != $0 && $0.kind != .folder }?.path ?? before.first { now[$0.path] == nil }?.path ?? ""
    }

    /// Everything that was copied, for BackupFile.write with the places in `copies`.
    func entries() -> [BackupEntry] { read().sorted { $0.unit < $1.unit }.flatMap(\.entries) }

    func forget() {
        try? FileManager.default.removeItem(at: folder)
        copied = []
    }
}
