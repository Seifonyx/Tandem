//
//  HomeScreenProfile.swift
//  Tandem
//
//  The one way iOS has to put several icons on the Home Screen at once: a profile with a web clip for each. Foundation
//  only, so ci/tests can run it on a Mac.
//

import CryptoKit
import Foundation

enum HomeScreenProfile {
    struct Icon {
        /// The app's folder in Tandem.
        var id: String
        var name: String
        var png: Data
        var link: URL
    }

    /// Always the same names: the next one takes the place of the last, so what isn't in it any more goes.
    static let identifier = "io.github.seifonyx.tandem.homescreen"

    static func make(_ icons: [Icon]) throws -> Data {
        let clips: [[String: Any]] = icons.map { icon in
            [
                "PayloadType": "com.apple.webClip.managed",
                "PayloadIdentifier": identifier + "." + uuid(icon.id).lowercased(),
                "PayloadUUID": uuid(icon.id),
                "PayloadVersion": 1,
                "PayloadDisplayName": icon.name,
                "PayloadDescription": "Opens \(icon.name) in Tandem",
                "PayloadOrganization": "Tandem",
                "Label": icon.name,
                "Icon": icon.png,
                "URL": icon.link.absoluteString,
                "FullScreen": true,
                "IgnoreManifestScope": true,
                "IsRemovable": true,
                "Precomposed": false,
            ]
        }
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadIdentifier": identifier,
            "PayloadUUID": uuid(identifier),
            "PayloadVersion": 1,
            "PayloadDisplayName": "Tandem apps",
            "PayloadDescription": "Icons for \(icons.map(\.name).joined(separator: ", ")). Made by Tandem on this iPhone. Removing it removes the icons.",
            "PayloadOrganization": "Tandem",
            "PayloadRemovalDisallowed": false,
            "PayloadContent": clips,
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    /// The same for the same name.
    static func uuid(_ name: String) -> String {
        let bytes = Array(SHA256.hash(data: Data(name.utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10],
                           bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])).uuidString
    }
}
