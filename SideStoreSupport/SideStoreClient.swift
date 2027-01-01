//
//  SideStoreClient.swift
//  SideStoreSupport
//
//  Created by s s on 2025/7/20.
//

import Foundation
import AppIntents
import OSLog

enum SideStoreIntentError: LocalizedError {
    case typeNotFound(String)
    case typeIsNotAppIntent(String)

    var errorDescription: String? {
        switch self {
        case .typeNotFound(let name):
            return "SideStore refresh intent type was not found: \(name)"
        case .typeIsNotAppIntent(let name):
            return "SideStore type is not an AppIntent: \(name)"
        }
    }
}

@available(iOS 17.0, *)
private func resolveType(_ mangledTypeName: String) throws -> any Any.Type {
    let bytes = Array(mangledTypeName.utf8)
    let resolvedType: Any.Type? = bytes.withUnsafeBufferPointer { buffer in
        guard let baseAddress = buffer.baseAddress else {
            return nil
        }

        // Swift exposes the runtime symbol swift_getTypeByMangledNameInContext
        // as _getTypeByMangledNameInContext. The name intentionally omits
        // the "$s" prefix, which is the form accepted for this module.
        return _getTypeByMangledNameInContext(
            baseAddress,
            UInt(buffer.count),
            genericContext: nil,
            genericArguments: nil
        )
    }

    guard let resolvedType else {
        throw SideStoreIntentError.typeNotFound(mangledTypeName)
    }

    return resolvedType
}

@available(iOS 17.0, *)
struct SideStoreIntentCaller {
    static let shared = SideStoreIntentCaller()
    
    // call this when a IntentContext already exists (when sidestore is loaded in LiveContainer itself)
    func callRefreshIntent(mangledTypeName: String) async throws {
        let resolvedType = try resolveType(mangledTypeName)
        guard let intentType = resolvedType as? any ProgressReportingIntent.Type else {
            throw SideStoreIntentError.typeIsNotAppIntent(mangledTypeName)
        }
        
        let intent = intentType.init()
        let _ = try await intent.perform()
    }
    
    // call this when no IntentContext exists (when sidestore is loaded in LiveProcess)
    func callRefreshIntent2(identifier: String, mangledTypeName: String, progressCallback: (Progress)->Void ) async throws {
        try await withUnsafeThrowingContinuation { (c: UnsafeContinuation<(), any Error>) in
            let parent = PrivateIntentRunner.run(
                        identifier: identifier,
                        mangledTypeName: mangledTypeName
                    ) { result, error in
                        print("performAction result=\(String(describing: result)), " +
                              "error=\(String(describing: error))")
                        if let error {
                            c.resume(throwing: error)
                        } else {
                            c.resume()
                        }
                    }
            if let parent {
                progressCallback(parent)
            }
        }
    }
}

@available(iOS 17.0, *)
@objc extension SideStoreClient {
    @objc(performRefreshForRealWithIdentifier:mangledTypeName:server:)
    func performRefreshForReal(identifier: String, mangledTypeName: String, server: any RefreshServer) {
        let now = UpdaterEnd.began()
        Task {
            defer { UpdaterEnd.finished(now) }
            do {
                var obs: NSKeyValueObservation? = nil
                try await SideStoreIntentCaller.shared.callRefreshIntent2(identifier: identifier, mangledTypeName: mangledTypeName) { progress in
                    obs = progress.observe(\.fractionCompleted, options: [.new]) { progress, change in
                        if let newValue = change.newValue {
                            server.updateProgress(newValue)
                        }
                    }
                }
                obs?.invalidate()
                server.finish(nil)
            } catch {
                server.finish(error.localizedDescription)
            }
        }
    }

}

/// Tandem: a renewal nobody sees runs in a process of its own, and that one has to end by itself. iOS pauses Tandem as soon as the renewal is over,
/// so a timer there doesn't come to it: on 1 January 2027 the renewal of 7:00 was done after 15 seconds and the updater still searched the
/// network at 15:19, as on the day before.
private enum UpdaterEnd {
    private static let queue = DispatchQueue(label: "io.github.seifonyx.tandem.updater.end")
    nonisolated(unsafe) private static var asked = 0

    /// Half an hour at most, also for one that never comes back.
    static func began() -> Int {
        queue.sync {
            asked += 1
            end(asked, after: 1800)
            return asked
        }
    }

    static func finished(_ now: Int) {
        // without Wi-Fi a refresh comes back when it is ready for Airplane Mode, and is asked to go on (TandemMobile.swift)
        let wait = hasWiFi ? 60 : 600
        queue.sync { end(now, after: wait) }
        print("[Tandem] the updater closes itself in \(wait) s, unless it is asked again")
    }

    private static func end(_ now: Int, after seconds: Int) {
        // by the clock on the wall: the other one stands still while the iPhone sleeps
        queue.asyncAfter(wallDeadline: .now() + .seconds(seconds)) {
            guard asked == now else { return }
            print("[Tandem] the updater closes itself")
            fflush(stdout)
            _exit(0)
        }
    }

    private static var hasWiFi: Bool {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return false }
        defer { freeifaddrs(first) }
        var next = first
        while let one = next?.pointee {
            next = one.ifa_next
            if let address = one.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET), String(cString: one.ifa_name) == "en0" { return true }
        }
        return false
    }
}
