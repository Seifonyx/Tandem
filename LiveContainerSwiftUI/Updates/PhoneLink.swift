//
//  PhoneLink.swift
//  Tandem
//
//  Whether the connection from the iPhone to itself is on (WireGuard). Without it nothing can be renewed or installed.
//

import Foundation

enum PhoneLink {
    /// Its address in WireGuard is 10.7.0.10 (SideStore.conf); LocalDevVPN has one of these too.
    static func isOff(_ addresses: [(name: String, address: String)]) -> Bool {
        // without Wi-Fi the updater goes another way, where WireGuard has to be off (ci/updater/TandemMobile.swift)
        addresses.contains { $0.name.hasPrefix("en") && !$0.address.hasPrefix("169.254.") }
            && !addresses.contains { $0.name.hasPrefix("utun") && $0.address.hasPrefix("10.7.0.") }
    }

    static var isOff: Bool { isOff(addresses()) }
    static var hasWiFi: Bool { addresses().contains { $0.name == "en0" && !$0.address.hasPrefix("169.254.") } }

    private static func addresses() -> [(name: String, address: String)] {
        var found: [(name: String, address: String)] = [], first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var next = first
        while let one = next?.pointee {
            next = one.ifa_next
            guard let address = one.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var number = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var text = [CChar](repeating: 0, count: 16)
            guard inet_ntop(AF_INET, &number, &text, 16) != nil else { continue }
            found.append((String(cString: one.ifa_name), String(cString: text)))
        }
        return found
    }
}
