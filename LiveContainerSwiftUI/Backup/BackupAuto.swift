//
//  BackupAuto.swift
//  Tandem
//
//  A backup a week that nobody has to think of, into a folder the person picked. Made while Tandem is used, because iOS has never given it a
//  moment in the background (150 times asked in the phone's log up to 31 December 2026), and because sign-ins can only be read while the iPhone is
//  unlocked. No app is closed for it: they are copied first (BackupSnapshot), and the copies are packed while the person goes on.
//

import Security
import SwiftUI

/// What opens the backups, in this iPhone's keychain. It never leaves this iPhone, and the password can't be read from it.
private enum BackupKeyStore {
    private static let one: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "io.github.seifonyx.tandem.backup", kSecAttrAccount as String: "key"]

    static func save(_ key: BackupKey) -> Bool {
        guard let data = try? JSONEncoder().encode(key) else { return false }
        forget()
        return SecItemAdd(one.merging([kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    static func read() -> BackupKey? {
        var found: CFTypeRef?
        guard SecItemCopyMatching(one.merging([kSecReturnData as String: true]) { $1 } as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return try? JSONDecoder().decode(BackupKey.self, from: data)
    }

    static func forget() { SecItemDelete(one as CFDictionary) }
}

@MainActor
final class BackupAuto: ObservableObject {
    static let shared = BackupAuto()

    enum Step: Equatable {
        case idle
        case copying(Int, Int)
        /// This app writes all the time. Nil for one that isn't named.
        case waiting(String?)
        case packing(Double)
    }

    enum Trouble: String, Error {
        /// These need the person.
        case folder, key, room, cloud
        /// Tried again by itself.
        case other

        var text: String { "td.backup.auto.trouble.\(rawValue)".loc }
    }

    @Published private(set) var isOn = UserDefaults.standard.data(forKey: folderKey) != nil
    @Published private(set) var step = Step.idle
    @Published private(set) var trouble = UserDefaults.standard.string(forKey: troubleKey).flatMap({ Trouble(rawValue: $0) }) {
        didSet { UserDefaults.standard.set(trouble?.rawValue, forKey: Self.troubleKey) }
    }
    /// Above the apps until it is on or the person said no, once.
    @Published private(set) var isOffered = UserDefaults.standard.data(forKey: folderKey) == nil && !UserDefaults.standard.bool(forKey: "TDBackupOffered")
    @Published private(set) var folderName = UserDefaults.standard.string(forKey: nameKey) ?? ""
    @Published private(set) var last = UserDefaults.standard.object(forKey: lastKey) as? Date
    @Published private(set) var lastSize = Int64(UserDefaults.standard.integer(forKey: sizeKey))

    private static let folderKey = "TDBackupFolder", nameKey = "TDBackupFolderName", madeKey = "TDBackupMade", lastKey = "TDBackupAutoLast", sizeKey = "TDBackupAutoSize",
                       failedKey = "TDBackupAutoFailed", troubleKey = "TDBackupAutoTrouble", copiesKey = "TDBackupCopies"
    private static var work: URL { LCPath.docPath.appendingPathComponent(".tandem-backup", isDirectory: true) }

    private var task: Task<Void, Never>?
    private init() {}

    // MARK: on and off

    func turnOn(_ password: String, _ folder: URL) async throws {
        let bookmark = try Self.bookmark(folder)
        let key = try await BackupManager.apart { try BackupLock.newKey(password) }
        // also one that is finished and waits for its folder: it opens with the password before this one
        await forgetCopies()
        guard BackupKeyStore.save(key) else { throw "td.backup.auto.noKey".loc }
        use(folder, bookmark)
        isOn = true
        stopOffering()
        log("on, into \(folder.lastPathComponent)")
        BackupManager.shared.planReminder()
        begin(after: 1)
    }

    func stopOffering() {
        isOffered = false
        UserDefaults.standard.set(true, forKey: "TDBackupOffered")
    }

    func change(_ folder: URL) async throws {
        let bookmark = try Self.bookmark(folder)
        await stop()
        use(folder, bookmark)
        log("into \(folder.lastPathComponent) from now on")
        begin(after: 1)
    }

    /// The backups stay where they are.
    func turnOff() {
        isOn = false
        [Self.folderKey, Self.nameKey, Self.madeKey, Self.failedKey, Self.lastKey, Self.sizeKey].forEach { UserDefaults.standard.removeObject(forKey: $0) }
        trouble = nil
        last = nil
        lastSize = 0
        BackupKeyStore.forget()
        BackupManager.shared.planReminder()
        log("off")
        Task { await forgetCopies() }
    }

    private func use(_ folder: URL, _ bookmark: Data) {
        folderName = folder.lastPathComponent
        UserDefaults.standard.set(bookmark, forKey: Self.folderKey)
        UserDefaults.standard.set(folderName, forKey: Self.nameKey)
        // those in the folder before this one stay there: nothing is taken away where nobody expects it
        UserDefaults.standard.removeObject(forKey: Self.madeKey)
        // the new folder gets its first one at once
        UserDefaults.standard.removeObject(forKey: Self.lastKey)
        UserDefaults.standard.removeObject(forKey: Self.failedKey)
        last = nil
        trouble = nil
    }

    private static func bookmark(_ folder: URL) throws -> Data {
        let isOpen = folder.startAccessingSecurityScopedResource()
        defer { if isOpen { folder.stopAccessingSecurityScopedResource() } }
        let place = folder.resolvingSymlinksInPath().path + "/"
        // what is in Tandem goes with Tandem
        for own in [LCPath.docPath, LCPath.lcGroupDocPath] where place.hasPrefix(own.resolvingSymlinksInPath().path + "/") { throw "td.backup.auto.inside".loc }
        return try folder.bookmarkData()
    }

    // MARK: when

    /// Each time Tandem comes on screen.
    func look() {
        let defaults = UserDefaults.standard
        Task { await lookAtCloud() }
        guard isOn, task == nil, !BackupManager.isBusy, BackupPlan.isDue(last: last, failed: defaults.object(forKey: Self.failedKey) as? Date, now: Date()),
              DataManager.shared.model.multiLCStatus != 2, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        // the first moments belong to the person
        begin(after: 15)
    }

    /// A backup that never leaves the iPhone is no use once the iPhone is gone: iCloud can be full.
    private func lookAtCloud() async {
        guard isOn, trouble == nil || trouble == .cloud, let last, Date().timeIntervalSince(last) > 86400,
              let name = UserDefaults.standard.stringArray(forKey: Self.madeKey)?.last, let folder = try? Self.folder() else { return }
        let isWaiting = try? await BackupManager.apart(.utility) { () -> Bool in
            let isOpen = folder.startAccessingSecurityScopedResource()
            defer { if isOpen { folder.stopAccessingSecurityScopedResource() } }
            let about = try folder.appendingPathComponent(name).resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
            return about.isUbiquitousItem == true && about.ubiquitousItemIsUploaded == false
        }
        guard let isWaiting, isWaiting != (trouble == .cloud) else { return }
        trouble = isWaiting ? .cloud : nil
        log(isWaiting ? "\(name) isn't in iCloud after a day" : "\(name) is in iCloud now")
    }

    func tryNow() {
        guard isOn, task == nil else { return }
        begin(after: 0)
    }

    /// Before the apps themselves are closed, saved or exchanged.
    func stop() async {
        task?.cancel()
        await task?.value
    }

    func forgetCopies() async {
        await stop()
        await Self.clear()
    }

    private static func clear() async {
        let work = Self.work
        UserDefaults.standard.removeObject(forKey: copiesKey)
        try? await BackupManager.apart { try? FileManager.default.removeItem(at: work) }
    }

    private func begin(after seconds: Double) {
        guard task == nil else { return }
        task = Task {
            do {
                try await Self.sleep(seconds)
                try await run()
                trouble = nil
                UserDefaults.standard.removeObject(forKey: Self.failedKey)
            } catch is CancellationError {
                log("stopped, it goes on another time")
            } catch {
                failed(error)
            }
            step = .idle
            task = nil
        }
    }

    private func failed(_ error: Error) {
        // a file or a sign-in that is only there while the iPhone is unlocked: nothing is wrong
        guard UIApplication.shared.isProtectedDataAvailable else { return log("the iPhone was locked: \(error)") }
        log("failed: \(error)")
        UserDefaults.standard.set(Date(), forKey: Self.failedKey)
        if let error = error as? Trouble { trouble = error }
        else if (error as? CocoaError)?.code == .fileWriteOutOfSpace { trouble = .room }
        else { trouble = .other }
    }

    // MARK: one backup

    private func run() async throws {
        let folder = try Self.folder()
        guard let key = BackupKeyStore.read() else { throw Trouble.key }
        let work = Self.work, out = work.appendingPathComponent("out", isDirectory: true)
        // made before, and the folder couldn't be reached
        if let file = Self.finished(out) {
            try await putAway(file, folder)
            return await Self.clear()
        }

        let before = (UserDefaults.standard.object(forKey: Self.copiesKey) as? Date).flatMap { abs(Date().timeIntervalSince($0)) < BackupPlan.copiesLast ? $0 : nil }
        let began = before ?? Date(), isFresh = before != nil
        UserDefaults.standard.set(began, forKey: Self.copiesKey)
        let places = BackupManager.places
        let snapshot = try await BackupManager.apart(.utility) { () -> BackupSnapshot in
            if !isFresh { try? FileManager.default.removeItem(at: work) }
            try? FileManager.default.removeItem(at: out)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            // iOS's own backup has the apps already
            var place = work, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? place.setResourceValues(values)
            return BackupSnapshot(folder: work, places: places)
        }
        try await copy(snapshot)
        try await calm()
        try await putAway(pack(snapshot, key, out), folder)
        log("\(Int(Date().timeIntervalSince(began))) s from the first copy to the end")
        await Self.clear()
    }

    private func copy(_ snapshot: BackupSnapshot) async throws {
        var pause = 3.0, told: Set<String> = []
        while true {
            let left = try await BackupManager.apart(.utility) { snapshot.left() }
            guard !left.isEmpty else { return }
            let all = snapshot.copied.count + left.count
            var writing: String?, isFurther = false
            for unit in left {
                try await calm()
                step = .copying(snapshot.copied.count, all)
                switch try await BackupManager.apart(.utility, { try snapshot.copy(unit) }) {
                case .copied: isFurther = true
                case .busy(let path):
                    writing = unit
                    // which kind of file it is, never its name in full
                    if told.insert(unit).inserted { log("\(name(of: unit) ?? "a hidden app") is writing (\(path.split(separator: "/").dropFirst(4).prefix(3).joined(separator: "/"))), copied again later") }
                }
            }
            guard let busy = writing else { continue }
            step = .waiting(name(of: busy))
            pause = isFurther ? 3 : min(pause * 1.5, 30)
            try await Self.sleep(pause)
        }
    }

    private func pack(_ snapshot: BackupSnapshot, _ key: BackupKey, _ out: URL) async throws -> URL {
        // some time to go on when Tandem is left in the middle; after that it waits until Tandem is there again
        let extra = ExtraTime()
        defer { extra.giveBack() }
        step = .packing(0)
        let apps = BackupManager.apps, settings = BackupManager.settings(), tandem = BackupManager.tandem, began = Date()
        let report = BackupManager.paced { [weak self] part in
            guard let self, case .packing = self.step else { return }
            self.step = .packing(part)
        }
        let (file, entries, signIns) = try await BackupManager.apart(.utility) { () -> (URL, Int, Int) in
            let entries = snapshot.entries(), bytes = entries.reduce(0) { $0 + $1.size }
            guard BackupManager.hasRoom(bytes) else { throw Trouble.room }
            let signIns = BackupSignIns.read(BackupManager.folders(snapshot.places))
            let secrets = try BackupManager.secrets(signIns.items, settings)
            let head = try BackupLock.newHead(key), part = out.appendingPathComponent("part")
            do {
                try BackupFile.write(to: part, head: head, seal: BackupLock.seal(key, head), about: BackupAbout(made: Date(), tandem: tandem, apps: apps, files: entries.count, bytes: bytes),
                                     secrets: secrets, entries: entries, from: snapshot.copies, isWhole: true, attributes: BackupManager.attributes, report: report)
                let whole = out.appendingPathComponent("whole.\(BackupFile.ending)")
                try FileManager.default.moveItem(at: part, to: whole)
                return (whole, entries.count, signIns.items.count)
            } catch {
                try? FileManager.default.removeItem(at: part)
                throw error
            }
        }
        log("made one of \(BackupManager.size(of: file) / 1024 / 1024) MB with \(entries) files and \(signIns) sign-ins in \(Int(Date().timeIntervalSince(began))) s, read again without a fault")
        return file
    }

    private func putAway(_ file: URL, _ folder: URL) async throws {
        let made = UserDefaults.standard.stringArray(forKey: Self.madeKey) ?? [], size = BackupManager.size(of: file)
        let day = BackupManager.day()
        let now = try await BackupManager.apart(.utility) { try Self.put(file, size, in: folder, day, made) }
        UserDefaults.standard.set(now, forKey: Self.madeKey)
        last = Date()
        lastSize = size
        UserDefaults.standard.set(last, forKey: Self.lastKey)
        UserDefaults.standard.set(Int(size), forKey: Self.sizeKey)
        BackupManager.shared.noteMade()
        log("put away as \(now.last ?? "?"), \(now.count) in the folder")
    }

    /// Returns the names of those that are there now and that Tandem made by itself. The older ones go only once the new one is there.
    private nonisolated static func put(_ file: URL, _ size: Int64, in folder: URL, _ day: String, _ made: [String]) throws -> [String] {
        let isOpen = folder.startAccessingSecurityScopedResource(), fm = FileManager.default
        defer { if isOpen { folder.stopAccessingSecurityScopedResource() } }
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { throw Trouble.folder }
        let name = BackupPlan.name(day, ending: BackupFile.ending) { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
        try coordinate(folder.appendingPathComponent(name), .forReplacing) { place in
            do {
                try fm.copyItem(at: file, to: place)
                guard BackupManager.size(of: place) == size else { throw CocoaError(.fileWriteUnknown) }
            } catch {
                try? fm.removeItem(at: place)
                throw error
            }
        }
        try? fm.removeItem(at: file)
        var kept = made.filter { $0 != name } + [name]
        for old in BackupPlan.old(kept) {
            let place = folder.appendingPathComponent(old)
            if fm.fileExists(atPath: place.path) {
                // another time then
                guard (try? coordinate(place, .forDeleting) { try fm.removeItem(at: $0) }) != nil else { continue }
            }
            kept.removeAll { $0 == old }
        }
        return kept
    }

    /// iCloud Drive and others want to know before something changes in them.
    private nonisolated static func coordinate(_ place: URL, _ options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> Void) throws {
        var refused: NSError?, result: Result<Void, Error> = .failure(CocoaError(.fileWriteUnknown))
        NSFileCoordinator().coordinate(writingItemAt: place, options: options, error: &refused) { url in result = Result { try body(url) } }
        if let refused { throw refused }
        try result.get()
    }

    // MARK: small things

    private static func folder() throws -> URL {
        guard let data = UserDefaults.standard.data(forKey: folderKey) else { throw Trouble.folder }
        var isOld = false
        guard let folder = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isOld) else { throw Trouble.folder }
        if isOld, let new = try? bookmark(folder) { UserDefaults.standard.set(new, forKey: folderKey) }
        return folder
    }

    private static func finished(_ out: URL) -> URL? {
        let file = out.appendingPathComponent("whole.\(BackupFile.ending)")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// Waits until Tandem is on screen and unlocked, and nothing else changes the apps.
    private func calm() async throws {
        try Task.checkCancellation()
        while UIApplication.shared.applicationState != .active || !UIApplication.shared.isProtectedDataAvailable || UpdateManager.shared.installing != nil || BackupManager.isBusy
            || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { try await Self.sleep(1) }
    }

    private static func sleep(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    /// Whose app or data it is. Nil for a hidden app.
    private func name(of unit: String) -> String? {
        let last = (unit as NSString).lastPathComponent, model = DataManager.shared.model
        let isIts = { (app: LCAppModel) in app.appInfo.relativeBundlePath == last || app.uiContainers.contains { $0.folderName == last } }
        if model.hiddenApps.contains(where: isIts) { return nil }
        return model.apps.first(where: isIts)?.displayName ?? "Tandem"
    }

    private func log(_ message: String) { TandemLog.write("backup by itself: \(message)") }
}

/// Above the apps, only when the person has to do something.
struct BackupTroubleRow: View {
    @ObservedObject private var auto = BackupAuto.shared

    var body: some View {
        if auto.isOn, let trouble = auto.trouble, trouble != .other {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(trouble.text)
                Spacer(minLength: 0)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal)
            .padding(.top, 8)
        }
    }
}

/// Once, above the apps: nothing else tells that Tandem can do it.
struct BackupOfferRow: View {
    let onProblem: (String) -> Void
    @ObservedObject private var auto = BackupAuto.shared
    @ObservedObject private var model = DataManager.shared.model
    @State private var asks = false
    @State private var password: String?

    var body: some View {
        if auto.isOffered, !auto.isOn, !model.apps.isEmpty, model.multiLCStatus != 2 {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: "externaldrive.badge.plus").font(.title3).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("td.backup.offer".loc).font(.headline)
                        Text("td.backup.offer.about".loc).font(.footnote).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 12) {
                    Button("td.backup.offer.yes".loc) { asks = true }.buttonStyle(.borderedProminent)
                    Button("td.backup.offer.no".loc) { auto.stopOffering() }.buttonStyle(.bordered)
                }
                .buttonBorderShape(.capsule)
            }
            .padding(.horizontal)
            .padding(.top)
            .sheet(isPresented: $asks, onDismiss: {
                // not before the password's page is gone: iOS's window would go with it
                guard let chosen = password else { return }
                password = nil
                FilePick.folder { folder in
                    guard let folder else { return }
                    Task { do { try await auto.turnOn(chosen, folder) } catch { onProblem(error.localizedDescription) } }
                }
            }) {
                BackupPasswordView(isNew: true, title: "td.backup.auto".loc, about: "td.backup.auto.password".loc) { password = $0 }
            }
        }
    }
}
