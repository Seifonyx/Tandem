//
//  BackupLock.swift
//  Tandem
//
//  Locks a backup with its password: the key is made of it slowly (PBKDF2), so that guessing is slow too, and each piece is locked with
//  AES-GCM, which also notices any change. The password is kept nowhere. Without it nobody can open the backup, Tandem neither.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

enum BackupLock {
    static let shortest = 8
    private static let rounds: UInt32 = 600_000

    static func newHead() throws -> BackupHead {
        var salt = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt) == errSecSuccess else { throw BackupProblem.broken }
        return BackupHead(rounds: rounds, salt: Data(salt))
    }

    /// Takes about half a second on purpose: never on the main thread.
    static func seal(_ password: String, _ head: BackupHead) throws -> BackupSeal {
        // the same letters typed on another keyboard can be other bytes
        let letters = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        var made = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), letters, letters.count, Array(head.salt), head.salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), head.rounds, &made, made.count)
        guard status == kCCSuccess else { throw BackupProblem.broken }
        let key = SymmetricKey(data: made)
        // every backup has a key of its own (its salt), so counting is enough for the pieces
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
