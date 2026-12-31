"""Tandem's changes to SideStore's code. Each must fit exactly once: a newer version of the code that differs stops the build."""
import pathlib, sys

INTENT = "AltStore/Intents/App Intents/RefreshAllAppsIntent.swift"

ONBOARDING = "SideStore/Views/Onboarding/OnboardingView.swift"
ERRORS = "SideStore/Core/Operations/Errors/OperationError.swift"
CELLULAR = "SideStore/Core/Shortcuts/CellularRefreshManager.swift"
WRAPPER = "SideStore/Core/DeviceApi/MinimuxerWrapper.swift"
EXECUTOR = "SideStore/Core/Operations/PipelineExecutor.swift"
PEERS = "Dependencies/minimuxer/Sources/Services/DeviceConnectionManager.swift"

CHANGES = [
    (INTENT, "import AppIntents\n", "import AppIntents\nimport CryptoKit\n"),
    # A sign-in that Apple refuses is tried 6 times at most, not 40: more could get the person's Apple account locked.
    ("Dependencies/SideSign/Sources/Anisette/SignInFailover.swift",
     "public static let identitiesPerServer = 20", "public static let identitiesPerServer = 3"),
    # Newer versions are installed with the renewal (TandemUpdates.swift): the other apps first, Tandem itself last.
    (INTENT,
     """        let installedApps = await context.perform { InstalledApp.fetchAppsForRefreshingAll(in: context) }
""",
     """        await TandemUpdates.look()
        let updated = await TandemUpdates.install(tandem: false)
        let tandemWaits = await TandemUpdates.isWaiting()
        let installedApps = await context.perform {
            InstalledApp.fetchAppsForRefreshingAll(in: context).filter {
                !updated.contains($0.bundleIdentifier) && !(tandemWaits && $0.bundleIdentifier == StoreApp.altstoreAppID)
            }
        }
        if tandemWaits
        {
            // one that fails must not keep Tandem from getting its own
            var fault: Error?
            if !installedApps.isEmpty { do { try await self.renew(installedApps) } catch { fault = error } }
            if await TandemUpdates.install(tandem: true).isEmpty
            {
                // the newer one couldn't be installed: the one that is there is renewed
                let own = await context.perform { InstalledApp.fetchAltStore(in: context).map { [$0] } ?? [] }
                try await self.renew(own)
            }
            if let fault { throw fault }
            return
        }
        guard !(installedApps.isEmpty && !updated.isEmpty) else { return }
        try await self.renew(installedApps)
    }

    func renew(_ installedApps: [InstalledApp]) async throws
    {
"""),
    # The certificate that Tandem and the other apps are signed with (XPCClient.m hands it over). Without it the sign-in offers to cancel
    # that one and make another, and every app signed with it would stop opening.
    ("SideStore/Core/Auth/Flows/CertificateProvisioningFlow.swift",
     """        if let mainBundleCertSerial = mainBundleCertSerial,
           let certificate = portalCertificates""",
     """        func bare(_ serial: String) -> Substring { serial.lowercased().drop { $0 == "0" } }
        if let data = UserDefaults.standard.data(forKey: "TDCertificateData") {
            do {
                var cert = try ALTCertificate(p12Data: data, password: UserDefaults.standard.string(forKey: "TDCertificatePassword") ?? "")
                if let certificate = portalCertificates.first(where: { bare($0.serialNumber) == bare(cert.serialNumber) }) {
                    cert.machineIdentifier = certificate.machineIdentifier
                    debugLog("[Tandem] signs with the certificate that Tandem has")
                    return cert
                }
                debugLog("[Tandem] Apple no longer has the certificate that Tandem has")
            } catch {
                debugLog("[Tandem] the certificate that Tandem has can't be read: \\(error.localizedDescription)")
            }
        }

        if let mainBundleCertSerial = mainBundleCertSerial,
           let certificate = portalCertificates"""),
    # Tandem's certificate, its shared apps and its widgets are in AltStore's group on a phone that had AltStore. SideStore takes a group of that
    # name away at the first renewal: Tandem would no longer see them, and iOS may delete them. It keeps it, under the name without the team.
    ("SideStore/Core/Operations/PipelineOperations/FetchProvisioningProfilesOperation.swift",
     """                    verboseLog("[FetchProvisioningProfiles] Removing application group: \\(group)")
                    applicationGroups.remove(at: index)
""", """                    applicationGroups[index] = "group.com.rileytestut.AltStore"
"""),
    # An update never takes an app's extensions away or asks about them: the keyboard is one of Tandem's.
    ("AltStore/Core/Extensions/UserDefaults+AltStore.swift", "AppExtensionCustomization.promptUser.rawValue,", "AppExtensionCustomization.keepAll.rawValue,"),
    # Never in a log, also if a later version writes all its settings into one
    ("AltStore/Core/Extensions/UserDefaults+AltStore.swift", """!key.hasPrefix("Apple") && !key.hasPrefix("NS")""",
     """!key.hasPrefix("TDCertificate") && !key.hasPrefix("LCCertificate") && !key.hasPrefix("Apple") && !key.hasPrefix("NS")"""),
    # LocalDevVPN was gone from every App Store looked at on 30 December 2026. WireGuard is there, and SideStore.conf fits it.
    ("AltStore/Core/Extensions/UserDefaults+AltStore.swift",
     "#keyPath(UserDefaults.enableEMPforWireguard): false", "#keyPath(UserDefaults.enableEMPforWireguard): true"),
    (ERRORS, """            return NSLocalizedString("Make sure LocalDevVPN is connected and running!", comment: "")""",
     """            return NSLocalizedString("Switch on the connection in WireGuard, then try again.", comment: "")"""),
    (ONBOARDING, "https://apps.apple.com/app/localdevvpn/id6755608044", "https://apps.apple.com/app/wireguard/id1441195209"),
    (ONBOARDING, """                Text(NSLocalizedString("LocalDevVPN", comment: ""))
""", """                Text(verbatim: "WireGuard")
"""),
    (ONBOARDING, "SideStore communicates with on-device services over a local loopback VPN. Enable LocalDevVPN before verifying.",
     "Your iPhone only installs apps that come over a connection. WireGuard makes one from the iPhone to itself. It stays on the iPhone, and your internet doesn't go through it.\\n\\n1. Get WireGuard.\\n2. Add the connection: choose WireGuard in the list that opens.\\n3. Switch it on in WireGuard, then come back here."),
    (ONBOARDING, """UIImage(named: "LocalDevVPN")""", """UIImage(named: "WireGuard")"""),  # there is none, so it shows a plain picture
    (ONBOARDING, "LocalDevVPN is connected.", "The connection is on."),
    (ONBOARDING, """                    SwiftUI.Button(action: verifyVPN) {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.horizontal.fill")
                            Text(NSLocalizedString("Verify VPN", comment: ""))
""", """                    SwiftUI.Button(action: { UIApplication.shared.open(appStoreURL) }) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.app")
                            Text(verbatim: "Get WireGuard")
                        }
                        .font(.headline)
                        .foregroundColor(.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(.ultraThinMaterial)
                        .cornerRadius(12)
                    }
                    #if !os(tvOS)
                    if #available(iOS 16, *), let connection = TandemConnection.file {
                        ShareLink(item: connection) {
                            HStack(spacing: 8) {
                                Image(systemName: "plus.circle")
                                Text(verbatim: "Add the connection")
                            }
                            .font(.headline)
                            .foregroundColor(.accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(.ultraThinMaterial)
                            .cornerRadius(12)
                        }
                    }
                    #endif
                    SwiftUI.Button(action: verifyVPN) {
                        HStack(spacing: 8) {
                            Image(systemName: "bolt.horizontal.fill")
                            Text(verbatim: "Check it")
"""),
    # it was only shown with LocalDevVPN missing, and there is a button for WireGuard above now
    (ONBOARDING, "                        if !isInstalled {\n", "                        if false {\n"),
    (ONBOARDING, """        if isInstalled {
            errorMessage = nil
            UIApplication.shared.open(vpnConnectURL, options: [:]) { success in
                if !success {
                    errorMessage = NSLocalizedString("LocalDevVPN is not installed on this device.", comment: "")
                }
            }
        } else {
            UIApplication.shared.open(vpnConnectURL, options: [:]) { success in
                if !success {
                    errorMessage = NSLocalizedString("LocalDevVPN is not installed on this device.", comment: "")
                }
            }
        }
""", """        if isInstalled {
            errorMessage = nil
            UIApplication.shared.open(vpnConnectURL)
        } else {
            errorMessage = "The connection is off. Switch it on in WireGuard, then come back."
        }
"""),
    (ONBOARDING, """private struct AppleIDStep: View {
""", """/// The connection as a file for WireGuard, which shows it by the file's name.
private enum TandemConnection {
    static let file: URL? = {
        guard let inside = Bundle.main.url(forResource: "SideStore", withExtension: "conf") else { return nil }
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("Tandem.conf")
        try? FileManager.default.removeItem(at: copy)
        do { try FileManager.default.copyItem(at: inside, to: copy) } catch { return inside }
        return copy
    }()
}

private struct AppleIDStep: View {
"""),
    # A folder of its own. AltStore's data is in the same shared storage: at its first start on the phone (30 December 2026) the updater renamed
    # AltStore's database and then couldn't read it, and its cleaning would have deleted the apps AltStore keeps there.
    ("Shared/Extensions/FileManager+SharedDirectories.swift",
     """        let sharedDirectoryURL = self.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
        return sharedDirectoryURL
""", """        guard let group = self.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else { return nil }
        let own = group.appendingPathComponent("TandemUpdater", isDirectory: true)
        try? self.createDirectory(at: own, withIntermediateDirectories: true)
        return own
"""),
    ("SideBackup/BackupEngine.swift", """        let backupsDirectory = sharedDirectoryURL.appendingPathComponent("Backups")
        
        // Use temporary""", """        let backupsDirectory = sharedDirectoryURL.appendingPathComponent("TandemUpdater").appendingPathComponent("Backups")
        
        // Use temporary"""),
    ("SideBackup/BackupEngine.swift", """        let backupsDirectory = sharedDirectoryURL.appendingPathComponent("Backups")
        let appBackupDirectory""", """        let backupsDirectory = sharedDirectoryURL.appendingPathComponent("TandemUpdater").appendingPathComponent("Backups")
        let appBackupDirectory"""),
    # and the database that build 1 renamed gets its name back
    ("SideStore/MaintenanceManager.swift", """    func migrateDatabaseFiles() async {
        let fileManager = FileManager.default
""", """    /// Only one that isn't the updater's own, and never over one that AltStore has made since.
    func putAltStoreDatabaseBack() {
        let files = FileManager.default
        guard let group = Bundle.main.altstoreAppGroup.flatMap({ files.containerURL(forSecurityApplicationGroupIdentifier: $0) }) else { return }
        let folder = group.appendingPathComponent("Database", isDirectory: true)
        let renamed = folder.appendingPathComponent("SideStore.sqlite"), right = folder.appendingPathComponent("AltStore.sqlite")
        guard files.fileExists(atPath: renamed.path) else { return }
        guard !files.fileExists(atPath: right.path) else {
            debugLog("[Tandem] AltStore has a new database already: the renamed one stays where it is")
            return
        }
        guard let about = try? NSPersistentStoreCoordinator.metadataForPersistentStore(ofType: NSSQLiteStoreType, at: renamed, options: [NSReadOnlyPersistentStoreOption: true]),
              !DatabaseManager.shared.persistentContainer.managedObjectModel.isConfiguration(withName: nil, compatibleWithStoreMetadata: about) else {
            debugLog("[Tandem] the database in AltStore's folder isn't AltStore's, or can't be read: left as it is")
            return
        }
        // the main file last: until it is there, the next start tries again
        for end in ["-wal", "-shm", ""] {
            let from = folder.appendingPathComponent("SideStore.sqlite" + end), to = folder.appendingPathComponent("AltStore.sqlite" + end)
            guard files.fileExists(atPath: from.path) else { continue }
            do { try files.moveItem(at: from, to: to) } catch {
                debugLog("[Tandem] AltStore's database could not be put back: \\(error.localizedDescription)")
                return
            }
        }
        debugLog("[Tandem] AltStore's database has its own name again")
    }

    func migrateDatabaseFiles() async {
        putAltStoreDatabaseBack()
        let fileManager = FileManager.default
"""),
    # At every start. Up to build 12 these two were in migrateDatabaseFiles above, which SideStore runs once and never again: Tandem's Update
    # button opened the updater and nothing came of it (31 December 2026).
    ("AltStore/AppDelegate.swift", """                await MaintenanceManager.shared.performDatabaseMigrationIfNeeded()
""", """                await MaintenanceManager.shared.performDatabaseMigrationIfNeeded()
                TandemTidy.start()
                TandemAsk.start()
"""),
    # Each part inside Tandem (the keyboard, the widget, the one that runs apps beside each other) has a profile of its own. SideStore looked for
    # them in the updater's folder, found none and renewed Tandem alone (30 December 2026), so they would have stopped a week after the install.
    ("AltStore/Core/Model/DatabaseManager/DatabaseManager.swift", """            installedApp.appExtensions = installedExtensions
""", """            installedApp.appExtensions = installedExtensions
            let parts = localAppBundle.appExtensions
            installedApp.useMainProfile = !parts.isEmpty && parts.allSatisfy {
                ($0.entitlements[ALTEntitlement.applicationIdentifier] as? String)?.hasSuffix(Bundle.Info.activeBundleIdentifier) ?? false
            }
            debugLog("[Tandem] parts inside that are renewed too: \\(installedApp.useMainProfile ? 0 : parts.count)")
"""),
    # WireGuard only greets the updater again some 20 seconds after it was opened, and a renewal before that failed at once
    ("SideStore/Core/DeviceApi/MinimuxerWrapper.swift", """public func ensureMinimuxerReady() async throws {
""", """/// Nothing that only the person can mend, such as a connection that is off.
private func isWorthWaiting(for error: MinimuxerError) -> Bool {
    switch error {
    case .noVPN, .invalidVPN, .noConnection, .invalidPairing: return false
    default: return true
    }
}

private func waitForWireGuard() async {
    guard UserDefaults.standard.enableEMPforWireguard, !CellularRefreshManager.shared.isEnabled else { return }
    let start = Date()
    var hasWaited = false
    while !Task.isCancelled, Date().timeIntervalSince(start) < 30 {
        guard case .failure(let error) = await isMinimuxerReady(), isWorthWaiting(for: error) else { break }
        hasWaited = true
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await bindConnectionConfig()
    }
    if hasWaited { debugLog("[Tandem] waited \\(Int(Date().timeIntervalSince(start))) s for WireGuard") }
}

public func ensureMinimuxerReady() async throws {
    await waitForWireGuard()
"""),
    # An app and its widget find the storage they share by the name in its Info.plist, as AltStore writes it: Apple's name for it has the team in it.
    # SideStore no longer writes it, so Setpoint's widget would have been empty after an install (30 December 2026).
    ("SideStore/Core/Operations/PipelineOperations/ResignAppOperation.swift", """            // To keep file providers working, remap the NSExtensionFileProviderDocumentGroup, if there is one.
""", """            if !appGroups.isEmpty {
                infoDictionary["ALTAppGroups"] = appGroups
                debugLog("[Tandem] shared storage of \\(newBundleID): \\(appGroups.joined(separator: ", "))")
            }
            // To keep file providers working, remap the NSExtensionFileProviderDocumentGroup, if there is one.
"""),
    # Mobile data: it stopped by itself without Wi-Fi. Now it tries, and the log says how far it came.
    ("SideStore/Core/DeviceApi/MinimuxerWrapper.swift", """    let isEnabled = CellularRefreshManager.shared.isEnabled
    return await minimuxer.core.isReady(withNetworkCheck: !isEnabled)
""", """    let result = await minimuxer.core.isReady(withNetworkCheck: false)
    if !minimuxer.network.isWifiSatisfied { debugLog("[Tandem] without Wi-Fi: \\(result)") }
    let port = remotePairingPortCache
    Task { await TandemProbe.shared.run(port: port) }
    return result
}

/// Who answers at the installer's port: tells a VPN that doesn't loop back from an iOS that doesn't listen. No addresses in the log.
actor TandemProbe {
    static let shared = TandemProbe()
    private var last = Date.distantPast

    func run(port: UInt16) async {
        guard Date().timeIntervalSince(last) > 20 else { return }
        last = Date()
        let places = [("vpn", "10.7.0.1"), ("lo0", "127.0.0.1")] + Self.own()
        let answers = await withTaskGroup(of: String.self) { group in
            for (name, host) in places { group.addTask { "\\(name) \\(await Self.knock(host, port))" } }
            var all: [String] = []
            for await one in group { all.append(one) }
            return all.sorted()
        }
        debugLog("[Tandem] who answers, Wi-Fi \\(minimuxer.network.isWifiSatisfied ? "on" : "off"): \\(answers.joined(separator: ", "))")
    }

    static func own() -> [(String, String)] {
        var found: [(String, String)] = [], first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var next = first
        while let one = next?.pointee {
            next = one.ifa_next
            guard let address = one.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let name = String(cString: one.ifa_name)
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard name != "lo0", getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.append((name, String(cString: text)))
        }
        return found
    }

    /// "yes" when it also answers the installer's greeting: iOS can take a call and say nothing.
    static func knock(_ host: String, _ port: UInt16) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                let line = Darwin.socket(AF_INET, SOCK_STREAM, 0)
                guard line >= 0 else { return continuation.resume(returning: "no socket") }
                _ = fcntl(line, F_SETFL, O_NONBLOCK)
                var to = sockaddr_in()
                to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                to.sin_family = sa_family_t(AF_INET)
                to.sin_port = port.bigEndian
                inet_pton(AF_INET, host, &to.sin_addr)
                let started = withUnsafePointer(to: &to) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(line, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
                var code: Int32 = started == 0 ? 0 : errno
                if code == EINPROGRESS {
                    var wait = pollfd(fd: line, events: Int16(POLLOUT), revents: 0)
                    var size = socklen_t(MemoryLayout<Int32>.size)
                    if poll(&wait, 1, 1500) > 0 { getsockopt(line, SOL_SOCKET, SO_ERROR, &code, &size) } else { code = ETIMEDOUT }
                }
                defer { Darwin.close(line) }
                guard code == 0 else { return continuation.resume(returning: "no (\\(String(cString: strerror(code))))") }
                let words = Data(#"{"message":{"plain":{"_0":{"request":{"_0":{"handshake":{"_0":{"hostOptions":{"attemptPairVerify":true},"wireProtocolVersion":19}}}}}}},"originatedBy":"host","sequenceNumber":0}"#.utf8)
                let greeting = [UInt8]("RPPairing".utf8) + [UInt8(words.count >> 8), UInt8(words.count & 255)] + [UInt8](words)
                var quiet: Int32 = 1
                setsockopt(line, SOL_SOCKET, SO_NOSIGPIPE, &quiet, socklen_t(MemoryLayout<Int32>.size))
                guard send(line, greeting, greeting.count, 0) == greeting.count else { return continuation.resume(returning: "hangs up") }
                var wait = pollfd(fd: line, events: Int16(POLLIN), revents: 0)
                guard poll(&wait, 1, 2000) > 0 else { return continuation.resume(returning: "silent") }
                var answer = [UInt8](repeating: 0, count: 64)
                continuation.resume(returning: recv(line, &answer, answer.count, 0) > 0 ? "yes" : "hangs up")
            }
        }
    }
"""),
    # Without Wi-Fi (TandemMobile.swift): Airplane Mode instead of SideStore's two shortcuts, and nothing the person has to switch on first.
    (CELLULAR, """import UIKit
import Minimuxer
""", """import UIKit
import UserNotifications
import Minimuxer
"""),
    (CELLULAR, "        return UserDefaults.standard.isCellularRefreshEnabled\n", "        return !TandemNetwork.hasWiFi\n"),
    (CELLULAR, "        return !minimuxer.network.isWifiSatisfied\n", "        return true\n"),
    (CELLULAR, """        guard !minimuxer.network.isWifiSatisfied else {
            debugLog("[CellularRefreshManager] Wi-Fi is active, skipping turnOff shortcut.")
            return false
        }

        let success = await turnOffData()
        if success {
            didTurnOffData = true
            let effectiveBaseDelay = turnOffDataBaseDelayOverride ?? AppConstants.Shortcuts.defaultTurnOffDataBaseDelay
            await sleep(baseDelay: effectiveBaseDelay, addOnDelay: addOnDelay)
            _ = await waitForMinimuxerReady(timeout: 2.0)
        }
        return success
""", """        let success = await TandemMobile.shared.waitForAirplaneMode()
        didTurnOffData = true
        return success
"""),
    (CELLULAR, """        let success = await turnOnData()
        if success {
            didTurnOffData = false
        }
        let effectiveBaseDelay = turnOnDataBaseDelayOverride ?? AppConstants.Shortcuts.defaultTurnOnDataBaseDelay
        await sleep(baseDelay: effectiveBaseDelay, addOnDelay: addOnDelay)
        return success
""", """        didTurnOffData = false
        await TandemMobile.shared.airplaneModeMayEnd(untilOnline: addOnDelay > 0)
        return true
"""),
    (WRAPPER, """    if CellularRefreshManager.shared.isEnabled && UserDefaults.standard.enableEMPforWireguard {
        throw OperationError.invalidVPN(
            reason: "WireGuard VPN is not supported with Cellular Refresh because iOS pauses the WireGuard tunnel when cellular data is toggled off."
        )
    }
""", ""),
    # the phone's own ID is remembered: no Airplane Mode for that
    ("SideStore/Core/Auth/Flows/DeviceRegistrationFlow.swift", "        let isCellularEnabled = CellularRefreshManager.shared.isEnabled\n",
     "        let isCellularEnabled = CellularRefreshManager.shared.isEnabled && (Keychain.shared.deviceUDID ?? \"\").isEmpty\n"),
    # SideStore forgets to write down the new dates of apps renewed this way.
    ("SideStore/Core/Operations/OperationContexts.swift", """    let certStatus: CertificateStatus?
}

final class SharedPipelineContext""", """    let certStatus: CertificateStatus?
    let provisioning: [String: ALTProvisioningProfile]
}

final class SharedPipelineContext"""),
    ("SideStore/Core/Operations/PipelineOperations/RefreshAppOperation.swift", """                certStatus: self.context.targetCertStatus
            ))
""", """                certStatus: self.context.targetCertStatus,
                provisioning: profiles
            ))
"""),
    ("SideStore/Core/Operations/StandaloneOperations/InjectBatchProfilesOperation.swift", """                        installedApp.certificateStatus = certStatus
                    }
""", """                        installedApp.certificateStatus = certStatus
                    }
                    if let profile = batch.provisioning.values.first { installedApp.update(provisioningProfile: profile) }
                    for installedExtension in installedApp.appExtensions {
                        guard let profile = batch.provisioning[installedExtension.bundleIdentifier] else { continue }
                        installedExtension.update(provisioningProfile: profile)
                    }
"""),
    ("SideStore/Core/Operations/PipelineRunner.swift", """            try await injectOp.execute()
        }
""", """            do { try await injectOp.execute() } catch { await CellularRefreshManager.shared.turnOnDataIfNeeded(); throw error }
            let dbContext = group.dbContext
            await WidgetDataManager.publishCurrentInstalledApps(in: dbContext)
            if let own = await dbContext.perform({ InstalledApp.fetchAltStore(in: dbContext) }) {
                let context = StandaloneOperationContext(steps: .scheduleExpirationWarningNotification, dbBackgroundContext: dbContext)
                try await ScheduleExpirationWarningNotificationOperation(installedApp: own, context: context).execute()
            }
        }
"""),
    # Clash Mi's own address says nothing about the one that leads back to the phone. It is the same one WireGuard has.
    (PEERS, "                !$0.interfaceAddresses.v4.isEmpty && $0.interfaceAddresses.v6.isEmpty \n", "                !$0.interfaceAddresses.v4.isEmpty\n"),
    (PEERS, "        // Priority 1: Destination Gateway from route table\n",
     "        addCandidate(\"10.7.0.1\", mask: \"255.255.255.255\")\n        // Priority 1: Destination Gateway from route table\n"),
    (INTENT, """    func perform() async throws -> some IntentResult & ProvidesDialog
    {
""", """    func perform() async throws -> some IntentResult & ProvidesDialog
    {
        if await TandemMobile.shared.takesOver
        {
            do
            {
                let text = try await TandemMobile.shared.step { try await self.refreshAllApps() }
                return .result(dialog: "\\(text)")
            }
            catch { throw IntentError(error) }
        }
"""),
    # How a renewal ended is written down (TandemReport.swift).
    (INTENT, """    func refreshAllApps() async throws
    {
""", """    func refreshAllApps() async throws
    {
        do { try await self.refreshThem() } catch { await TandemReport.write(error); throw error }
        await TandemReport.write(nil)
    }

    func refreshThem() async throws
    {
"""),
    # How far an app is that is being installed (TandemProgress.swift). A renewal has no such step.
    (EXECUTOR, "import CoreData\nimport SideSign\n", "import CoreData\nimport SideSign\nimport UserNotifications\n"),
    (EXECUTOR, """        for pipelineStep in pipelineSteps {
""", """        let installs = pipelineSteps.contains { if case .installApp = $0.step { return true } else { return false } }
        let tandemProgress = installs ? await TandemProgress(operation, context) : nil
        defer {
            let isDone = finalApp != nil
            if let tandemProgress { Task { @MainActor in tandemProgress.end(isDone: isDone) } }
        }

        for pipelineStep in pipelineSteps {
            await tandemProgress?.at(pipelineStep.step)
"""),
]

root = pathlib.Path(sys.argv[1])
for name, before, after in CHANGES:
    path = root / name
    text = path.read_text(encoding="utf-8").replace("\r\n", "\n")
    if text.count(before) != 1: sys.exit(f"{name}: found {text.count(before)} times: {before}")
    path.write_text(text.replace(before, after), encoding="utf-8")
    print(f"changed {name}")
# what SideStore runs only once is no place for what has to run at every start
if "TandemAsk.start()" not in (root / "AltStore/AppDelegate.swift").read_text(encoding="utf-8") or ".start()" in (root / "SideStore/MaintenanceManager.swift").read_text(encoding="utf-8"):
    sys.exit("TandemAsk has to be started in AppDelegate")
# the same words in two of the errors
path = root / ERRORS
text, words = path.read_text(encoding="utf-8"), "Please make sure LocalDevVPN is connected and running properly."
if text.count(words) != 2: sys.exit(f"{ERRORS}: found {text.count(words)} times: {words}")
path.write_text(text.replace(words, "Switch on the connection in WireGuard, then try again."), encoding="utf-8")
for name, added in (INTENT, "TandemUpdates"), (INTENT, "TandemOffer"), (INTENT, "TandemAsk"), (CELLULAR, "TandemMobile"), (EXECUTOR, "TandemProgress"), (EXECUTOR, "TandemReport"):
    with open(root / name, "a", encoding="utf-8") as file: file.write((pathlib.Path(__file__).parent / f"{added}.swift").read_text(encoding="utf-8"))
    print(f"added {added}")
