//
//  BackupFiles.swift
//  Tandem
//
//  Which files are in a backup, and how they get back: everything is unpacked beside what is there and only then exchanged, app by
//  app, with the old ones set aside until all of it is in place. Foundation only, for ci/tests.
//

import Foundation

enum BackupRules {
    /// The folders whose contents are saved and exchanged one by one: an app, the data of an app, a folder of tweaks. "home" is Tandem's
    /// own storage, "group" the one it shares with a second LiveContainer. The updater's own (Documents/SideStore) is left out on purpose:
    /// the sign-in at Apple and the key to the phone's installer have no place in a file that is carried around.
    static let roots = ["Applications", "Data/Application", "Data/AppGroup", "Tweaks", "Tandem"].map { "home/" + $0 }
        + ["Applications", "Data/Application", "Data/AppGroup", "Tweaks"].map { "group/" + $0 }

    static func root(of path: String) -> String? { roots.first { path.hasPrefix($0 + "/") } }

    /// What an app can make again by itself, what is only true for this moment, and what is left of an update.
    static func leavesOut(_ path: String) -> Bool {
        guard let root = root(of: path) else { return true }
        let parts = path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
        if root.hasSuffix("Applications") { return parts[0].hasSuffix(".tandem-old") || !parts[0].hasSuffix(".app") }
        if root.hasSuffix("Tandem") { return parts[0] != "Extensions" }
        guard root.contains("/Data/") else { return false }
        let inside = Array(parts.dropFirst())
        if inside == [".tandem-state"] { return true }
        // the folders themselves stay: an app may count on them
        if inside.count > 1, ["tmp", "SystemData"].contains(inside[0]) { return true }
        if inside.first == "Library", inside.dropFirst().first == "WebKit", let name = inside.last, SiteRules.isCutOff(name) { return true }
        return zip(inside, inside.dropFirst()).enumerated().contains { $0.element == ("Library", "Caches") && inside.count > $0.offset + 2 }
    }

    /// Only names that stay below one of the folders above.
    static func isSafe(_ path: String) -> Bool {
        guard root(of: path) != nil, !path.contains("\0") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// iOS gives Tandem's storage a new name when Tandem is installed anew, so a link into it is kept without that name.
    static func packed(_ target: String, _ places: [String: String]) -> String {
        for (mark, place) in places.sorted(by: { $0.value.count > $1.value.count }) {
            for start in [place, "/private" + place] where target == start || target.hasPrefix(start + "/") { return "@" + mark + target.dropFirst(start.count) }
        }
        return target
    }

    static func unpacked(_ target: String, _ places: [String: String]) -> String {
        for (mark, place) in places where target == "@" + mark || target.hasPrefix("@" + mark + "/") { return place + target.dropFirst(mark.count + 1) }
        return target
    }
}

/// Where "home" and "group" are on this phone.
struct BackupPlaces {
    var home: URL
    var group: URL?

    func url(_ path: String) -> URL? {
        if path.hasPrefix("home/") { return home.appendingPathComponent(String(path.dropFirst(5))) }
        if path.hasPrefix("group/") { return group?.appendingPathComponent(String(path.dropFirst(6))) }
        return nil
    }

    var paths: [String: String] {
        var paths = ["home": home.path]
        paths["group"] = group?.path
        return paths
    }
}

enum BackupFiles {
    /// Everything that goes into a backup, folders before what is in them.
    static func list(_ places: BackupPlaces) throws -> [BackupEntry] {
        var found: [BackupEntry] = []
        for unit in units(places) { try add(unit, places, &found) }
        return found
    }

    /// Of one app, the data of one app, or one folder of tweaks.
    static func list(_ unit: String, _ places: BackupPlaces) throws -> [BackupEntry] {
        var found: [BackupEntry] = []
        try add(unit, places, &found)
        return found
    }

    /// What is copied and exchanged as one.
    static func units(_ places: BackupPlaces) -> [String] { BackupRules.roots.flatMap { names($0, places) } }

    private static func names(_ path: String, _ places: BackupPlaces) -> [String] {
        ((places.url(path).flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }) ?? []).sorted().map { path + "/" + $0 }
            .filter { BackupRules.isSafe($0) && !BackupRules.leavesOut($0) }
    }

    /// What an app itself keeps out of iOS's own backups because it can be loaded again, such as songs kept for speed.
    private static func isLeftOut(_ path: String, _ places: BackupPlaces) -> Bool {
        #if canImport(ObjectiveC)
        guard path.contains("/Data/"), let place = places.url(path) else { return false }
        return (try? place.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup ?? false
        #else
        return false
        #endif
    }

    private static func add(_ path: String, _ places: BackupPlaces, _ found: inout [BackupEntry]) throws {
        try Task.checkCancellation()
        guard let place = places.url(path)?.path, !isLeftOut(path, places), let about = try? FileManager.default.attributesOfItem(atPath: place) else { return }
        var entry = BackupEntry(kind: .file, path: path, mode: (about[.posixPermissions] as? NSNumber)?.intValue,
                                changed: (about[.modificationDate] as? Date)?.timeIntervalSince1970)
        switch about[.type] as? FileAttributeType {
        case .typeDirectory?:
            entry.kind = .folder
            found.append(entry)
            for next in names(path, places) { try add(next, places, &found) }
        case .typeRegular?:
            entry.size = (about[.size] as? NSNumber)?.int64Value ?? 0
            found.append(entry)
        case .typeSymbolicLink?:
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: place) else { return }
            entry.kind = .link
            entry.target = BackupRules.packed(target, places.paths)
            found.append(entry)
        default: return
        }
    }

    /// - did: how many bytes more are done.
    static func save(_ entries: [BackupEntry], _ places: BackupPlaces, to writer: BackupWriter, did: (Int) -> Void) throws {
        for entry in entries {
            try Task.checkCancellation()
            guard entry.kind == .file else {
                try writer.begin(entry)
                continue
            }
            guard let place = places.url(entry.path) else { continue }
            // it went since the list was made: then it isn't in the backup
            guard let file = try? FileHandle(forReadingFrom: place) else {
                if FileManager.default.fileExists(atPath: place.path) { throw BackupProblem.changed(place.lastPathComponent) }
                continue
            }
            defer { try? file.close() }
            try writer.begin(entry)
            var left = entry.size
            while left > 0 {
                try Task.checkCancellation()
                let isRead = try pool { () -> Bool in
                    guard let part = try file.read(upToCount: Int(min(left, Int64(BackupWriter.piece)))), !part.isEmpty else { return false }
                    try writer.put(part)
                    left -= Int64(part.count)
                    did(part.count)
                    return true
                }
                if !isRead { throw BackupProblem.changed(place.lastPathComponent) }
            }
        }
    }

    /// Everything after the first two entries, into a folder of its own. Nothing outside that folder is touched.
    static func unpack(_ reader: BackupReader, into folder: URL, _ places: BackupPlaces, did: (Int) -> Void) throws -> Int {
        let fm = FileManager.default
        var links: Set<String> = [], dates: [(String, Date)] = [], count = 0
        while true {
            try Task.checkCancellation()
            let entry = try reader.next()
            if entry.kind == .end { break }
            guard [.folder, .file, .link].contains(entry.kind), BackupRules.isSafe(entry.path) else { throw BackupProblem.unsafe(entry.path) }
            // through a link something could end up anywhere
            var above = entry.path as NSString
            while above.length > 0 {
                above = above.deletingLastPathComponent as NSString
                if links.contains(above as String) { throw BackupProblem.unsafe(entry.path) }
            }
            let place = folder.appendingPathComponent(entry.path)
            try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            let mode = entry.mode.map { $0 & 0o777 }
            switch entry.kind {
            case .folder:
                try fm.createDirectory(at: place, withIntermediateDirectories: true)
                try fm.setAttributes([.posixPermissions: (mode ?? 0) | 0o700], ofItemAtPath: place.path)
            case .link:
                try fm.createSymbolicLink(atPath: place.path, withDestinationPath: BackupRules.unpacked(entry.target ?? "", places.paths))
                links.insert(entry.path)
            default:
                guard fm.createFile(atPath: place.path, contents: nil, attributes: [.posixPermissions: (mode ?? 0) | 0o600]) else { throw CocoaError(.fileWriteUnknown) }
                let file = try FileHandle(forWritingTo: place)
                defer { try? file.close() }
                try reader.body(entry) { part in
                    try Task.checkCancellation()
                    try pool { try file.write(contentsOf: part) }
                    did(part.count)
                }
            }
            if entry.kind != .link, let changed = entry.changed { dates.append((place.path, Date(timeIntervalSince1970: changed))) }
            count += 1
        }
        // the folders last: writing into one changes its date
        for (path, date) in dates.reversed() { try? fm.setAttributes([.modificationDate: date], ofItemAtPath: path) }
        return count
    }

    /// iOS frees what was read only at the end of a piece of work otherwise, and a backup is one long one.
    static func pool<T>(_ work: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: work)
        #else
        return try work()
        #endif
    }
}

/// Exchanges what is there for what was unpacked. All of it or nothing: what was there is set aside, and goes back when something fails,
/// also when iOS ended Tandem in the middle (`recover`).
struct BackupSwap {
    /// "new" and "old" inside it have the same folders as a backup, and "swap.json" lists what is being exchanged.
    let folder: URL
    let places: BackupPlaces
    private struct Unit: Codable { var path: String }
    private var journal: URL { folder.appendingPathComponent("swap.json") }
    private func new(_ path: String) -> URL { folder.appendingPathComponent("new").appendingPathComponent(path) }
    private func old(_ path: String) -> URL { folder.appendingPathComponent("old").appendingPathComponent(path) }

    /// Apps, data and tweaks that are there and not in the backup stay as they are.
    @discardableResult
    func run() throws -> Int {
        let fm = FileManager.default
        var units: [Unit] = []
        for root in BackupRules.roots {
            let names = (try? fm.contentsOfDirectory(atPath: new(root).path)) ?? []
            // of a storage this phone doesn't have
            if !names.isEmpty, places.url(root) == nil { throw BackupProblem.unsafe(root) }
            units += names.map { Unit(path: root + "/" + $0) }
        }
        try JSONEncoder().encode(units).write(to: journal, options: .atomic)
        do {
            for unit in units {
                guard let place = places.url(unit.path) else { continue }
                try fm.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
                if Self.isThere(place) {
                    let aside = old(unit.path)
                    try fm.createDirectory(at: aside.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: place, to: aside)
                }
                try fm.moveItem(at: new(unit.path), to: place)
            }
            // from here on the new ones count
            try fm.removeItem(at: journal)
        } catch {
            putBack(units)
            throw error
        }
        return units.count
    }

    /// Can be cut off anywhere and done again: nothing is deleted, and what is still in "new" was never exchanged or is back already.
    private func putBack(_ units: [Unit]) {
        let fm = FileManager.default
        var isAllBack = true
        for unit in units {
            guard let place = places.url(unit.path) else { continue }
            // gone from "new": it is in place
            if !Self.isThere(new(unit.path)) { try? fm.moveItem(at: place, to: new(unit.path)) }
            if Self.isThere(old(unit.path)) {
                do { try fm.moveItem(at: old(unit.path), to: place) } catch { isAllBack = false }
            }
        }
        // otherwise the next start tries again
        if isAllBack { try? fm.removeItem(at: journal) }
    }

    /// At every start. True when a restore was cut off in the middle and what was there before is back.
    func recover() -> Bool {
        guard Self.isThere(folder) else { return false }
        var isBack = false
        if Self.isThere(journal) {
            if let data = try? Data(contentsOf: journal), let units = try? JSONDecoder().decode([Unit].self, from: data) { putBack(units) }
            // as long as the list is there, "old" has the only copy of something
            guard !Self.isThere(journal) else { return false }
            isBack = true
        }
        try? FileManager.default.removeItem(at: folder)
        return isBack
    }

    /// A link that leads nowhere is there too.
    private static func isThere(_ place: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: place.path)) != nil }
}
