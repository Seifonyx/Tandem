//
//  BackupFile.swift
//  Tandem
//
//  Writes a backup and reads it once from end to end: one that can't be opened is noticed today, not on the day it is needed.
//  Foundation only, for ci/tests.
//

import Foundation

enum BackupFile {
    static let ending = "tandembackup"

    /// - isWhole: every file has to be there. Of copies nobody touches it has to, of the apps themselves one can have gone meanwhile.
    static func write(to place: URL, head: BackupHead, seal: BackupSeal, about: BackupAbout, secrets: Data, entries: [BackupEntry], from places: BackupPlaces,
                      isWhole: Bool, attributes: [FileAttributeKey: Any] = [:], report: (Double) -> Void) throws {
        guard FileManager.default.createFile(atPath: place.path, contents: nil, attributes: attributes) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo: place)
        defer { try? handle.close() }
        let writer = try BackupWriter(handle, head: head, seal: seal), bytes = Double(max(about.bytes, 1))
        try writer.add(.about, JSONEncoder().encode(about))
        try writer.add(.secrets, secrets)
        var done: Int64 = 0
        try BackupFiles.save(entries, places, to: writer) {
            done += Int64($0)
            report(0.75 * Double(done) / bytes)
        }
        try writer.finish()

        let (reader, again) = try open(place, seal: seal)
        guard again == about else { throw BackupProblem.broken }
        done = 0
        var count = 0
        while true {
            try Task.checkCancellation()
            let entry = try reader.next()
            if entry.kind == .end { break }
            if ![.about, .secrets].contains(entry.kind) { count += 1 }
            guard entry.size > 0 else { continue }
            try reader.body(entry) { _ in }
            guard entry.kind == .file else { continue }
            done += entry.size
            report(0.75 + 0.25 * Double(done) / bytes)
        }
        guard !isWhole || count == entries.count else { throw BackupProblem.broken }
    }

    /// The reader is behind the first entry then, which says what the backup is.
    static func open(_ file: URL, seal: BackupSeal) throws -> (BackupReader, BackupAbout) {
        let handle = try FileHandle(forReadingFrom: file)
        let reader = BackupReader(handle, head: try BackupReader.head(of: handle), seal: seal)
        let entry = try reader.next()
        guard entry.kind == .about, entry.size < 1 << 24 else { throw BackupProblem.broken }
        return (reader, try JSONDecoder().decode(BackupAbout.self, from: reader.take(Int(entry.size))))
    }
}
