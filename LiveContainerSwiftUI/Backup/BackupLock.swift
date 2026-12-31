//
//  BackupLock.swift
//  Tandem
//
//  Locks a backup with its password: the key is made of it slowly (PBKDF2), so that guessing is slow too, and each piece is locked with
//  AES-GCM, which also notices any change. The password is kept nowhere. Without it nobody can open the backup.
//
//  Backups that make themselves can't ask for it each time: for those the key made of it is in this iPhone's keychain (`BackupKey`). The password
//  can't be read from it.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Made of a password, slowly. The same one opens every backup with the same salt and rounds.
struct BackupKey: Codable, Equatable {
    var rounds: UInt32
    var salt: Data
    var secret: Data
}

enum BackupLock {
    static let shortest = 8
    private static let rounds: UInt32 = 600_000

    private static func random() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw BackupProblem.broken }
        return Data(bytes)
    }

    static func newKey(_ password: String) throws -> BackupKey { try key(password, rounds: rounds, salt: random()) }

    /// Of one new backup. Never used twice.
    static func newHead(_ key: BackupKey) throws -> BackupHead { BackupHead(rounds: key.rounds, salt: key.salt, own: try random()) }

    static func seal(_ password: String, _ head: BackupHead) throws -> BackupSeal { try seal(key(password, rounds: head.rounds, salt: head.salt), head) }

    /// Takes about half a second on purpose: never on the main thread.
    static func key(_ password: String, rounds: UInt32, salt: Data) throws -> BackupKey {
        // the same letters typed on another keyboard can be other bytes
        let letters = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        var made = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), letters, letters.count, Array(salt), salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), rounds, &made, made.count)
        guard status == kCCSuccess else { throw BackupProblem.broken }
        return BackupKey(rounds: rounds, salt: salt, secret: Data(made))
    }

    static func seal(_ key: BackupKey, _ head: BackupHead) throws -> BackupSeal {
        let made = SymmetricKey(data: key.secret)
        let key = head.own.isEmpty ? made : HKDF<SHA256>.deriveKey(inputKeyMaterial: made, salt: head.own, info: Data("Tandem backup".utf8), outputByteCount: 32)
        // every backup has a key of its own (its salt, or what is its own), so counting is enough for the pieces
        let nonce = { (number: UInt64) in try AES.GCM.Nonce(data: Data(count: 4) + (0..<8).map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }) }
        return BackupSeal(
            close: { plain, about, number in
                let box = try AES.GCM.seal(plain, using: key, nonce: nonce(number), authenticating: about)
                return box.ciphertext + box.tag
            },
            open: { closed, about, number in
                guard closed.count >= 16 else { throw BackupProblem.broken }
                let box = try AES.GCM.SealedBox(nonce: nonce(number), ciphertext: closed.dropLast(16), tag: closed.suffix(16))
                return try AES.GCM.open(box, using: key, authenticating: about)
            },
            shrink: { try? (($0 as NSData).compressed(using: .lzfse) as Data) },
            grow: { try (($0 as NSData).decompressed(using: .lzfse) as Data) })
    }
}
