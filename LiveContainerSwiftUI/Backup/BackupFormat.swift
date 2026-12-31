//
//  BackupFormat.swift
//  Tandem
//
//  The one file a backup is: a head, then pieces of 1 MB, each made smaller and locked by itself, so that a phone with little
//  memory can write and read any size. Inside the pieces: what the backup is, the sign-ins, then every file. Foundation only, for ci/tests.
//

import Foundation

enum BackupProblem: Error, Equatable {
    case notABackup, newer, wrongPassword, broken
    /// This file was changed by something while it was read.
    case changed(String)
    case unsafe(String)
}

/// What locks the pieces and makes them smaller (BackupLock.swift). `about` is locked with a piece and `number` is its place, so none
/// can be left out, exchanged or put elsewhere.
struct BackupSeal {
    var close: (_ plain: Data, _ about: Data, _ number: UInt64) throws -> Data
    var open: (_ closed: Data, _ about: Data, _ number: UInt64) throws -> Data
    /// Nil when it wouldn't get smaller.
    var shrink: (Data) -> Data?
    var grow: (Data) throws -> Data
}

/// The first kind (4.1) has a salt for its password and nothing else. The second (4.2) also has 16 bytes of its `own`, because backups that make
/// themselves share the salt: without them two backups would be locked with the same key.
struct BackupHead: Equatable {
    static let magic = Data("TDBACKUP".utf8), shortest = 29, longest = 45
    var rounds: UInt32
    var salt: Data
    var own = Data()

    private var version: UInt8 { own.isEmpty ? 1 : 2 }
    var data: Data { Self.magic + [version] + BackupNumber.write(rounds) + salt + own }

    init(rounds: UInt32, salt: Data, own: Data = Data()) {
        self.rounds = rounds
        self.salt = salt
        self.own = own
    }

    /// How long the head is that starts like this.
    static func length(_ start: Data) throws -> Int {
        let start = Data(start)
        guard start.count >= 9, start.prefix(8) == magic else { throw BackupProblem.notABackup }
        switch start[8] {
        case 1: return shortest
        case 2: return longest
        default: throw BackupProblem.newer
        }
    }

    init(_ data: Data) throws {
        let data = Data(data)
        guard data.count == (try Self.length(data)) else { throw BackupProblem.notABackup }
        rounds = BackupNumber.read(data[9..<13])
        salt = Data(data[13..<29])
        own = Data(data[29...])
        // no more than a phone does in some seconds, whatever the file asks for
        guard (1...10_000_000).contains(rounds) else { throw BackupProblem.broken }
    }
}

enum BackupNumber {
    static func write(_ number: UInt32) -> Data { Data((0..<4).map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }) }
    static func read(_ data: Data) -> UInt32 { data.reversed().reduce(0) { $0 << 8 | UInt32($1) } }
}

/// One thing in a backup. A file is followed by `size` bytes, and so are the first two kinds.
struct BackupEntry: Codable, Equatable {
    enum Kind: String, Codable { case about, secrets, folder, file, link, end }
    var kind: Kind
    /// "home/Applications/Some.app/Info.plist": where it belongs, by the names in BackupRules.roots.
    var path = ""
    var size: Int64 = 0
    var mode: Int?
    var changed: Double?
    /// Of a link.
    var target: String?
}

/// What is shown before anything is restored.
struct BackupAbout: Codable, Equatable {
    struct App: Codable, Equatable { var name: String; var version: String }
    var made: Date
    var tandem: String
    var apps: [App]
    var files: Int
    var bytes: Int64
}

final class BackupWriter {
    static let piece = 1 << 20
    private let file: FileHandle, head: Data, seal: BackupSeal
    private var waiting = Data()
    private var number: UInt64 = 0

    init(_ file: FileHandle, head: BackupHead, seal: BackupSeal) throws {
        self.file = file
        self.head = head.data
        self.seal = seal
        try file.write(contentsOf: self.head)
    }

    /// The caller writes `entry.size` bytes after it.
    func begin(_ entry: BackupEntry) throws {
        let line = try JSONEncoder().encode(entry)
        try put(BackupNumber.write(UInt32(line.count)) + line)
    }

    func put(_ data: Data) throws {
        waiting.append(data)
        while waiting.count > Self.piece {
            try flush(Data(waiting.prefix(Self.piece)), isLast: false)
            waiting = Data(waiting.dropFirst(Self.piece))
        }
    }

    func add(_ kind: BackupEntry.Kind, _ data: Data) throws {
        try begin(BackupEntry(kind: kind, size: Int64(data.count)))
        try put(data)
    }

    func finish() throws {
        try begin(BackupEntry(kind: .end))
        try flush(waiting, isLast: true)
        waiting = Data()
        try file.synchronize()
    }

    private func flush(_ plain: Data, isLast: Bool) throws {
        let small = seal.shrink(plain).flatMap { $0.count < plain.count ? $0 : nil }
        let flags: UInt8 = (isLast ? 1 : 0) | (small == nil ? 0 : 2)
        let closed = try seal.close(small ?? plain, head + [flags], number)
        try file.write(contentsOf: BackupNumber.write(UInt32(closed.count)) + [flags] + closed)
        number += 1
    }
}

final class BackupReader {
    private let file: FileHandle, head: Data, seal: BackupSeal
    private var ready = Data()
    private var number: UInt64 = 0
    private var isOver = false

    static func head(of file: FileHandle) throws -> BackupHead {
        var data = try file.read(upToCount: BackupHead.shortest) ?? Data()
        let more = try BackupHead.length(data) - data.count
        if more > 0 { data += try file.read(upToCount: more) ?? Data() }
        return try BackupHead(data)
    }

    /// The file is read from where `head(of:)` left it.
    init(_ file: FileHandle, head: BackupHead, seal: BackupSeal) {
        self.file = file
        self.head = head.data
        self.seal = seal
    }

    func next() throws -> BackupEntry {
        let length = Int(BackupNumber.read(try take(4)))
        guard length < 1 << 16, let entry = try? JSONDecoder().decode(BackupEntry.self, from: try take(length)), entry.size >= 0 else { throw BackupProblem.broken }
        // the end is the end: nothing may be cut off, and nothing may follow
        if entry.kind == .end {
            guard isOver, ready.isEmpty, try file.read(upToCount: 1)?.isEmpty ?? true else { throw BackupProblem.broken }
        }
        return entry
    }

    func take(_ count: Int) throws -> Data {
        while ready.count < count { try more() }
        defer { ready = Data(ready.dropFirst(count)) }
        return Data(ready.prefix(count))
    }

    /// In parts, so that a large file never is in memory as a whole.
    func body(_ entry: BackupEntry, _ use: (Data) throws -> Void) throws {
        var left = entry.size
        while left > 0 {
            if ready.isEmpty { try more() }
            let part = Data(ready.prefix(Int(min(left, Int64(ready.count)))))
            ready = Data(ready.dropFirst(part.count))
            left -= Int64(part.count)
            try use(part)
        }
    }

    private func more() throws { try BackupFiles.pool { try readPiece() } }

    private func readPiece() throws {
        guard !isOver else { throw BackupProblem.broken }
        guard let start = try file.read(upToCount: 5), start.count == 5 else { throw BackupProblem.broken }
        let length = Int(BackupNumber.read(Data(start.prefix(4)))), flags = Data(start)[4]
        guard length <= BackupWriter.piece + 1024, let closed = try file.read(upToCount: length), closed.count == length else { throw BackupProblem.broken }
        let opened: Data
        do { opened = try seal.open(closed, head + [flags], number) } catch { throw number == 0 ? BackupProblem.wrongPassword : BackupProblem.broken }
        ready.append(flags & 2 == 0 ? opened : try seal.grow(opened))
        isOver = flags & 1 == 1
        number += 1
    }
}
