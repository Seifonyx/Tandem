//
//  BackupSignIns.swift
//  Tandem
//
//  Where the apps inside keep that someone is signed in: iOS's keychain, not their files. Each entry carries the name of the app's own
//  folder ("alis", LiveContainer's SecItem.m), so only entries of apps inside are read, never Tandem's certificate or the updater's sign-in.
//

import Foundation
import Security

enum BackupSignIns {
    private static let mark = "alis"
    private static let shared = ".com.kdt.livecontainer.shared"

    private static let common: [CFString] = [kSecAttrAccessible, kSecAttrLabel, kSecAttrSynchronizable]
    private static let password: [CFString] = common + [kSecAttrAccount, kSecAttrDescription, kSecAttrComment, kSecAttrCreator, kSecAttrType, kSecAttrIsInvisible, kSecAttrIsNegative]
    /// What is kept of each kind: what an app can have set itself.
    private static let kinds: [(name: String, kind: CFString, keeps: [String])] = [
        ("genp", kSecClassGenericPassword, names(password + [kSecAttrService, kSecAttrGeneric])),
        ("inet", kSecClassInternetPassword, names(password + [kSecAttrServer, kSecAttrProtocol, kSecAttrAuthenticationType, kSecAttrPort, kSecAttrPath, kSecAttrSecurityDomain])),
        ("keys", kSecClassKey, names(common + [kSecAttrKeyClass, kSecAttrKeyType, kSecAttrKeySizeInBits, kSecAttrEffectiveKeySize, kSecAttrApplicationLabel, kSecAttrApplicationTag])),
    ]

    private static func names(_ keys: [CFString]) -> [String] { keys.map { $0 as String } }

    /// - missed: entries iOS doesn't hand out, such as those that ask for Face ID each time.
    static func read(_ folders: [String]) -> (items: [[String: Any]], missed: Int) {
        var items: [[String: Any]] = [], missed = 0
        for folder in folders {
            for kind in kinds {
                var found: CFTypeRef?
                let all: [String: Any] = [kSecClass as String: kind.kind, mark: folder, kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnPersistentRef as String: true,
                                          kSecAttrSynchronizable as String: kSecAttrSynchronizableAny, kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip]
                guard SecItemCopyMatching(all as CFDictionary, &found) == errSecSuccess, let entries = found as? [Data] else { continue }
                for entry in entries {
                    var one: CFTypeRef?
                    let query: [String: Any] = [kSecValuePersistentRef as String: entry, kSecReturnAttributes as String: true, kSecReturnData as String: true,
                                                kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip]
                    guard SecItemCopyMatching(query as CFDictionary, &one) == errSecSuccess, let about = one as? [String: Any], let data = about[kSecValueData as String] as? Data,
                          let group = number(about[kSecAttrAccessGroup as String] as? String) else {
                        missed += 1
                        continue
                    }
                    var values = about.filter { kind.keeps.contains($0.key) && PropertyListSerialization.propertyList($0.value, isValidFor: .binary) }
                    values[kSecValueData as String] = data
                    items.append(["kind": kind.name, "folder": folder, "group": group, "values": values])
                }
            }
        }
        return (items, missed)
    }

    /// The entries of these apps are exchanged for the ones given. An app whose own can't be written keeps what it had.
    static func write(_ items: [[String: Any]], team: String) -> (written: Int, failed: Int) {
        var written = 0, failed = 0
        for (folder, new) in Dictionary(grouping: items, by: { $0["folder"] as? String ?? "" }) where !folder.isEmpty {
            let before = read([folder]).items
            forget(folder)
            let done = new.filter { add($0, folder, team) }.count
            if done == 0 {
                forget(folder)
                before.forEach { _ = add($0, folder, team) }
            }
            written += done
            failed += new.count - done
        }
        return (written, failed)
    }

    private static func add(_ item: [String: Any], _ folder: String, _ team: String) -> Bool {
        guard let kind = kinds.first(where: { $0.name == item["kind"] as? String }), let values = item["values"] as? [String: Any], let group = item["group"] as? Int else { return false }
        var entry = values.filter { kind.keeps.contains($0.key) || $0.key == kSecValueData as String }
        entry[kSecClass as String] = kind.kind
        entry[mark] = folder
        entry[kSecAttrAccessGroup as String] = team + shared + (group == 0 ? "" : ".\(group)")
        return SecItemAdd(entry as CFDictionary, nil) == errSecSuccess
    }

    private static func forget(_ folder: String) {
        for kind in kinds {
            SecItemDelete([kSecClass as String: kind.kind, mark: folder, kSecAttrSynchronizable as String: kSecAttrSynchronizableAny] as [String: Any] as CFDictionary)
        }
    }

    /// "TEAM.com.kdt.livecontainer.shared.12" is 12. The team can be another one by the time it is restored.
    private static func number(_ group: String?) -> Int? {
        guard let group, let end = group.range(of: shared) else { return nil }
        let rest = group[end.upperBound...]
        return rest.isEmpty ? 0 : Int(rest.dropFirst())
    }
}
