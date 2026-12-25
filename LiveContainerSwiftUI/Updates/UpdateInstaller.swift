//
//  UpdateInstaller.swift
//  Tandem
//
//  Replaces one app with its update. Needs no screen, so it also works while Tandem is in the background.
//

import Foundation

enum UpdateProblem: LocalizedError {
    /// The app is open: its files must not change under it. Tried again later.
    case running(String)

    var errorDescription: String? {
        switch self {
        case .running(let name): return String(format: "td.updates.running %@".loc, name)
        }
    }
}

@MainActor
enum UpdateInstaller {
    private nonisolated static let folderPrefix = "tandem-update-"

    /// What an update left behind when Tandem was closed in the middle of it.
    nonisolated static func cleanUp() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? [] where name.hasPrefix(folderPrefix) {
            try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(name))
        }
    }

    /// Throws when it couldn't, and then the installed version is untouched.
    static func install(_ update: UpdateManager.Update, onlyWiFi: Bool, isRunning: @MainActor (LCAppModel) -> Bool) async throws {
        let app = update.app
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let new = try await download(update.found.entry.url, onlyWiFi: onlyWiFi, to: work)
        guard let info = LCAppInfo(bundlePath: new.path) else { throw "lc.appList.infoPlistCannotReadError".loc }
        guard info.bundleIdentifier() == app.appInfo.bundleIdentifier() else { throw "td.updates.differentApp".loc }
        try Task.checkCancellation()

        // it may have been opened during the download; from here on it can't be until the update is done
        guard !isRunning(app) else { throw UpdateProblem.running(app.displayName) }
        app.isAppRunning = true
        defer { app.isAppRunning = false }

        let name: String = app.appInfo.relativeBundlePath
        let place = (app.uiIsShared ? LCPath.lcGroupBundlePath : LCPath.bundlePath).appendingPathComponent(name)
        let old = try UpdateFiles.setAside(place)
        do {
            try fm.moveItem(at: new, to: place)
            guard let installed = LCAppInfo(bundlePath: place.path) else { throw "lc.appList.appInfoInitError".loc }
            installed.relativeBundlePath = name
            try await sign(installed, like: app)
            LCAppModel.copy(fromApp: app, toAppInfo: installed)
            installed.installationDate = Date.now
            installed.updateOrigin = UpdateOrigin(update.found.entry).stored
            try? fm.removeItem(at: old)
            show(installed, insteadOf: app)
        } catch {
            try? UpdateFiles.putBack(old)
            throw error
        }
    }

    /// Returns the app's folder, unpacked.
    private static func download(_ url: URL, onlyWiFi: Bool, to work: URL) async throws -> URL {
        let fm = FileManager.default
        var request = URLRequest(url: url)
        request.allowsExpensiveNetworkAccess = !onlyWiFi
        request.allowsConstrainedNetworkAccess = !onlyWiFi
        let (file, response) = try await URLSession.shared.download(for: request)
        let ipa = work.appendingPathComponent("app.ipa")
        try fm.moveItem(at: file, to: ipa)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) { throw "HTTP \(status)" }

        let from = ipa.path, to = work.path
        let result = await Task.detached(priority: .utility) {
            extract(from, to, Progress.discreteProgress(totalUnitCount: 100))
        }.value
        guard result == 0 else { throw "lc.appList.urlFileIsNotIpaError".loc }
        try? fm.removeItem(at: ipa)
        let payload = work.appendingPathComponent("Payload")
        guard let name = try fm.contentsOfDirectory(atPath: payload.path).first(where: { $0.hasSuffix(".app") }) else {
            throw "lc.appList.bundleNotFondError".loc
        }
        return payload.appendingPathComponent(name)
    }

    private static func sign(_ installed: LCAppInfo, like app: LCAppModel) async throws {
        if app.uiDontSign || LCUtils.appGroupUserDefault.bool(forKey: "LCDontSignApp") {
            installed.dontSign = true
        }
        var problem: String? = nil
        var isSigned = false
        await withUnsafeContinuation { (done: UnsafeContinuation<Void, Never>) in
            installed.patchExecAndSignIfNeed(completionHandler: { success, error in
                problem = error
                isSigned = success
                done.resume()
            }, progressHandler: { _ in }, forceSign: false)
        }
        guard isSigned else { throw (problem ?? "lc.common.error").loc }
    }

    private static func show(_ installed: LCAppInfo, insteadOf app: LCAppModel) {
        let model = DataManager.shared.model
        let new = LCAppModel(appInfo: installed, delegate: app.delegate)
        if let index = model.hiddenApps.firstIndex(of: app) {
            model.hiddenApps[index] = new
        } else if let index = model.apps.firstIndex(of: app) {
            model.apps[index] = new
        }
    }
}
