//
//  BackupManager.swift
//  Tandem
//
//  Makes a backup and brings one back. The open apps are closed first: a database that is being written can't be copied.
//

import UIKit
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class BackupManager: ObservableObject {
    static let shared = BackupManager()
    /// Nothing may be opened or updated while files are copied or exchanged.
    nonisolated(unsafe) private(set) static var isBusy = false

    enum Step: Equatable {
        case idle
        case working(String, Double)
        /// Finished, and not yet put anywhere.
        case made(URL, Int64)
        case opened(BackupAbout)
        /// Read from end to end and whole, with this many sign-ins.
        case tested(BackupAbout, Int)
        case restored(String)
        case failed(String)
    }

    @Published private(set) var step = Step.idle { didSet { if case .working = step { Self.isBusy = true } else { Self.isBusy = false } } }
    @Published private(set) var last = UserDefaults.standard.object(forKey: lastKey) as? Date
    @Published var reminds = UserDefaults.standard.object(forKey: remindKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(reminds, forKey: Self.remindKey)
            planReminder()
        }
    }

    private static let lastKey = "TDBackupLast", remindKey = "TDBackupReminds", reminder = "td.backup.reminder"
    static var places: BackupPlaces {
        BackupPlaces(home: LCPath.docPath, group: LCPath.lcGroupDocPath == LCPath.docPath ? nil : LCPath.lcGroupDocPath)
    }
    private static var swap: BackupSwap { BackupSwap(folder: LCPath.docPath.appendingPathComponent(".tandem-restore", isDirectory: true), places: places) }
    private static let outbox = FileManager.default.temporaryDirectory.appendingPathComponent("TandemBackup", isDirectory: true)

    private var work: Task<Void, Never>?
    private var chosen: (file: URL, head: BackupHead, seal: BackupSeal, about: BackupAbout)?
    private init() {}

    /// At every start, before the apps are looked for.
    static func cleanUp() {
        if swap.recover() { log("a restore was cut off in the middle, everything is as it was before") }
        try? FileManager.default.removeItem(at: outbox)
    }

    // MARK: making one

    func make(_ password: String) {
        start("td.backup.making".loc) { [self] in
            try await closeApps()
            let apps = Self.apps, settings = Self.settings(), places = Self.places, folder = Self.outbox, tandem = Self.tandem, day = Self.day()
            let report = progress("td.backup.making".loc)
            let began = Date()
            let (file, size, count, missed) = try await Self.apart { () -> (URL, Int64, Int, Int) in
                let entries = try BackupFiles.list(places), bytes = entries.reduce(0) { $0 + $1.size }
                try Self.needsRoom(bytes)
                let fm = FileManager.default
                try? fm.removeItem(at: folder)
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                let place = folder.appendingPathComponent("Tandem \(day).\(BackupFile.ending)")
                do {
                    let key = try BackupLock.newKey(password), head = try BackupLock.newHead(key)
                    let about = BackupAbout(made: Date(), tandem: tandem, apps: apps, files: entries.count, bytes: bytes)
                    let signIns = BackupSignIns.read(Self.folders(places))
                    try BackupFile.write(to: place, head: head, seal: BackupLock.seal(key, head), about: about, secrets: Self.secrets(signIns.items, settings), entries: entries,
                                         from: places, isWhole: false, attributes: Self.attributes, report: report)
                    return (place, Self.size(of: place), signIns.items.count, signIns.missed)
                } catch {
                    try? fm.removeItem(at: folder)
                    throw error
                }
            }
            Self.log("made one of \(size / 1024 / 1024) MB in \(Int(Date().timeIntervalSince(began))) s, read again without a fault, \(count) sign-ins\(missed > 0 ? ", \(missed) that iOS doesn't hand out" : "")")
            step = .made(file, size)
            save()
        }
    }

    /// Asks where it goes. It is moved there, so it needs no room twice.
    func save() {
        guard case .made(let file, _) = step else { return }
        FilePick.save(file) { [weak self] place in
            guard let self, place != nil else { return }
            try? FileManager.default.removeItem(at: Self.outbox)
            Self.log("put away")
            self.step = .idle
            self.noteMade()
        }
    }

    func noteMade() {
        last = Date()
        UserDefaults.standard.set(last, forKey: Self.lastKey)
        planReminder()
    }

    func throwAway() {
        try? FileManager.default.removeItem(at: Self.outbox)
        close()
    }

    // MARK: bringing one back

    func choose(_ then: @escaping (URL) -> Void) {
        FilePick.open { if let file = $0 { then(file) } }
    }

    func open(_ file: URL, _ password: String) {
        start("td.backup.opening".loc) { [self] in
            chosen = try await Self.apart {
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let head = try BackupReader.head(of: handle), seal = try BackupLock.seal(password, head)
                return (file, head, seal, try BackupFile.open(file, seal: seal).1)
            }
            step = chosen.map { .opened($0.about) } ?? .idle
        }
    }

    /// Everything restoring reads, and nothing is written.
    func test(_ file: URL, _ password: String) {
        start("td.backup.testing".loc) { [self] in
            // iOS's copy of the file that was picked
            defer { try? FileManager.default.removeItem(at: file) }
            let report = progress("td.backup.testing".loc), began = Date()
            let (about, count, signIns) = try await Self.apart { () -> (BackupAbout, Int, Int) in
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let seal = try BackupLock.seal(password, BackupReader.head(of: handle))
                let found = try BackupFile.check(file, seal: seal, report: report)
                guard let secrets = try PropertyListSerialization.propertyList(from: found.secrets, format: nil) as? [String: Any] else { throw BackupProblem.broken }
                return (found.about, found.count, (secrets["signIns"] as? [[String: Any]])?.count ?? 0)
            }
            Self.log("tested the one of \(about.made): whole, \(about.apps.count) apps, \(count) of \(about.files) files and folders, \(signIns) sign-ins, \(about.bytes / 1024 / 1024) MB, in \(Int(Date().timeIntervalSince(began))) s")
            step = .tested(about, signIns)
        }
    }

    func restore() {
        guard let chosen else { return }
        start("td.backup.restoring".loc) { [self] in
            try await closeApps()
            let places = Self.places, swap = Self.swap
            guard let team: String = LCSharedUtils.teamIdentifier() else { throw BackupProblem.broken }
            let report = progress("td.backup.restoring".loc)
            let (units, signIns, failed, settings) = try await Self.apart { () -> (Int, Int, Int, [String: Any]) in
                try Self.needsRoom(chosen.about.bytes)
                _ = swap.recover()
                // something of an earlier one that can't be put back yet
                guard !FileManager.default.fileExists(atPath: swap.folder.path) else { throw CocoaError(.fileWriteNoPermission) }
                do {
                    let (reader, _) = try BackupFile.open(chosen.file, seal: chosen.seal)
                    let entry = try reader.next()
                    guard entry.kind == .secrets, entry.size < 1 << 28,
                          let secrets = try PropertyListSerialization.propertyList(from: reader.take(Int(entry.size)), format: nil) as? [String: Any] else { throw BackupProblem.broken }
                    var done: Int64 = 0
                    let new = swap.folder.appendingPathComponent("new", isDirectory: true)
                    try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
                    _ = try BackupFiles.unpack(reader, into: new, places) {
                        done += Int64($0)
                        report(Double(done) / Double(max(chosen.about.bytes, 1)))
                    }
                    // all of it is there and whole: only now is anything exchanged
                    let units = try swap.run()
                    let (written, failed) = BackupSignIns.write(secrets["signIns"] as? [[String: Any]] ?? [], team: team)
                    _ = swap.recover()
                    return (units, written, failed, secrets["settings"] as? [String: Any] ?? [:])
                } catch {
                    _ = swap.recover()
                    throw error
                }
            }
            Self.use(settings)
            // copies of how it was before
            await BackupAuto.shared.forgetCopies()
            Self.log("restored the one of \(chosen.about.made): \(units) apps, folders and tweaks, \(signIns) sign-ins\(failed > 0 ? ", \(failed) could not be written" : "")")
            forgetChosen()
            step = .restored(failed > 0 ? "td.backup.restored.some".loc : "td.backup.restored.about".loc)
        }
    }

    /// The apps, their data and the settings are only read at the start.
    func startAnew() { LCSharedUtils.launchToGuestApp(withClassicMode: 0) }

    // MARK: both

    func close() {
        forgetChosen()
        step = .idle
    }

    func cancel() { work?.cancel() }

    private func forgetChosen() {
        // iOS's copy of the file that was picked
        if let file = chosen?.file { try? FileManager.default.removeItem(at: file) }
        chosen = nil
    }

    private func start(_ title: String, _ body: @escaping @MainActor () async throws -> Void) {
        guard !Self.isBusy else { return }
        step = .working(title, 0)
        UIApplication.shared.isIdleTimerDisabled = true
        let extra = ExtraTime()
        work = Task {
            do {
                await BackupAuto.shared.stop()
                try await body()
            } catch is CancellationError {
                Self.log("cancelled")
                step = chosen.map { .opened($0.about) } ?? .idle
            } catch {
                Self.log("failed: \(error)")
                step = .failed(Self.words(error))
            }
            UIApplication.shared.isIdleTimerDisabled = false
            extra.giveBack()
        }
    }

    /// Ten times a second at most, whatever the files are like.
    private func progress(_ title: String) -> @Sendable (Double) -> Void {
        Self.paced { part in
            guard case .working = BackupManager.shared.step else { return }
            BackupManager.shared.step = .working(title, part)
        }
    }

    static func paced(_ show: @escaping @MainActor (Double) -> Void) -> @Sendable (Double) -> Void {
        let pace = Pace()
        return { part in
            guard pace.isDue(part) else { return }
            Task { @MainActor in show(min(part, 1)) }
        }
    }

    private final class Pace: @unchecked Sendable {
        private var last = Date.distantPast
        func isDue(_ part: Double) -> Bool {
            guard Date().timeIntervalSince(last) > 0.1 else { return false }
            last = Date()
            return true
        }
    }

    /// Away from the main thread, and ended with the task that waits for it.
    nonisolated static func apart<T>(_ priority: TaskPriority = .userInitiated, _ body: @escaping () throws -> T) async throws -> T {
        let task = Task.detached(priority: priority) { try body() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func closeApps() async throws {
        guard UpdateManager.shared.installing == nil else { throw "td.backup.updating".loc }
        if #available(iOS 16.0, *) { StageManager.shared.closeAll() }
        for _ in 0..<50 where MultitaskManager.isMultitasking() { try await Task.sleep(nanoseconds: 200_000_000) }
        guard !MultitaskManager.isMultitasking() else { throw "td.backup.closeFirst".loc }
        // the last of them still writes for a moment
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    // MARK: what a backup says

    nonisolated static let attributes: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]

    /// A hidden app isn't named, also not in here.
    static var apps: [BackupAbout.App] {
        DataManager.shared.model.apps.map { BackupAbout.App(name: $0.displayName, version: $0.version) }.sorted { $0.name < $1.name }
    }

    static var tandem: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    /// "2027-01-03", where the person is.
    static func day() -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: Date())
    }

    nonisolated static func secrets(_ signIns: [[String: Any]], _ settings: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["signIns": signIns, "settings": settings], format: .binary, options: 0)
    }

    /// Of the data of all apps, on both storages.
    nonisolated static func folders(_ places: BackupPlaces) -> [String] {
        ["home/Data/Application", "group/Data/Application"].compactMap(places.url).flatMap { (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? [] }
            .filter { !$0.hasPrefix(".") }
    }

    nonisolated static func size(of file: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private nonisolated static func needsRoom(_ bytes: Int64) throws {
        guard hasRoom(bytes) else { throw String(format: "td.backup.noRoom %@".loc, ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) }
    }

    nonisolated static func hasRoom(_ bytes: Int64) -> Bool {
        let free = (try? LCPath.docPath.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
        if free > bytes, free - bytes > 200 << 20 { return true }
        log("needs \(bytes / 1024 / 1024 + 200) MB, free are \(free / 1024 / 1024)")
        return false
    }

    private static func words(_ error: Error) -> String {
        switch error as? BackupProblem {
        case .notABackup?: return "td.backup.notOne".loc
        case .newer?: return "td.backup.newer".loc
        case .wrongPassword?: return "td.backup.wrongPassword".loc
        case .broken?, .unsafe?: return "td.backup.broken".loc
        case .changed(let name)?: return String(format: "td.backup.changed %@".loc, name)
        case nil: return error.localizedDescription
        }
    }

    // MARK: settings

    /// What the person chose. Nothing that belongs to this one phone or installation: no certificate, team or bookmarks.
    private static let kept = ["LCMultitaskMode", "LCLaunchInMultitaskMode", "LCLaunchMultitaskMaximized", "LCMultitaskBottomWindowBar", "LCMaxOneAppOnStage", "LCAutoEndPiP",
                               "LCHideCollapsedDock", "LCDockWidth", "LCAppGridOrder", "LCHiddenAppGridOrder", "LCIconColumns", "LCAppListLayout", "LCAppListSortOrder", "LCTabOrder", "LCHiddenTabs", "LCStartupTab", "LCFrameShortcutIcons", "LCStrictHiding", "LCRedirectURLToHost",
                               "LCRestartTerminatedApp", "LCSkipTerminatedScreen", "LCSwitchAppWithoutAsking", "LCOpenWebPageWithoutAsking", "LCKeepSelectedWhenQuit",
                               "LCAltStoreSourceURLs", "darkModeIcon", "dynamicColors", "TDHandleFraction", "TDHandleOnRight", "TDUpdateAutomatically", "TDHomeScreenApps",
                               "TDExtensionsOff", "TDAdList", "TDNotInWidgets", "TDWebsiteToHomeScreen", "TDRestingApps", remindKey]
    private static var stores: [String: UserDefaults] { ["own": .standard, "shared": LCUtils.appGroupUserDefault] }

    static func settings() -> [String: Any] {
        var all: [String: Any] = [:]
        for (name, store) in stores {
            var values: [String: Any] = [:]
            for key in kept {
                if let value = store.object(forKey: key), PropertyListSerialization.propertyList(value, isValidFor: .binary) { values[key] = value }
            }
            all[name] = values
        }
        return all
    }

    private static func use(_ settings: [String: Any]) {
        for (name, store) in stores {
            for (key, value) in settings[name] as? [String: Any] ?? [:] where kept.contains(key) { store.set(value, forKey: key) }
        }
        // the cards of apps that were open belong to what is gone
        ["TDOpenApps", "TDOnScreen"].forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }

    // MARK: reminding

    /// Two weeks after the last one. iOS keeps it, so it comes even when Tandem isn't opened. With backups that make themselves it only comes when they don't.
    func planReminder() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.reminder])
        let isAuto = BackupAuto.shared.isOn
        guard reminds || isAuto, let last = isAuto ? Date() : last else { return }
        let left = last.addingTimeInterval(14 * 86400).timeIntervalSinceNow
        guard left > 60 else { return }
        let content = UNMutableNotificationContent()
        content.title = "td.backup.remind.title".loc
        content.body = isAuto ? "td.backup.remind.auto".loc : "td.backup.remind.body".loc
        let request = UNNotificationRequest(identifier: Self.reminder, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: left, repeats: false))
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            try? await center.add(request)
        }
    }

    private nonisolated static func log(_ message: String) { TandemLog.write("backup: \(message)") }
}

/// iOS's own window for files. One at a time.
@MainActor
final class FilePick: NSObject, UIDocumentPickerDelegate {
    private static var current: FilePick?
    private let done: (URL?) -> Void

    private init(_ done: @escaping (URL?) -> Void) { self.done = done }

    static func save(_ file: URL, done: @escaping (URL?) -> Void) { show(UIDocumentPickerViewController(forExporting: [file], asCopy: false), done) }
    /// Any file can be picked: iOS doesn't know this kind, and what is in it is looked at anyway.
    static func open(done: @escaping (URL?) -> Void) { show(UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true), done) }

    static func folder(done: @escaping (URL?) -> Void) { show(UIDocumentPickerViewController(forOpeningContentTypes: [.folder]), done) }

    private static func show(_ picker: UIDocumentPickerViewController, _ done: @escaping (URL?) -> Void) {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return done(nil) }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let pick = FilePick(done)
        current = pick
        picker.delegate = pick
        picker.shouldShowFileExtensions = true
        top.present(picker, animated: true)
    }

    private func end(_ url: URL?) {
        Self.current = nil
        done(url)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { end(urls.first) }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { end(nil) }
}
