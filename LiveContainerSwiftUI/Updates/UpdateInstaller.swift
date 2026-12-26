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
            discard(fm.temporaryDirectory.appendingPathComponent(name))
        }
    }

    /// An app is thousands of files: deleted on the side, so that nothing on screen waits for it.
    private nonisolated static func discard(_ folder: URL) {
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Throws when it couldn't, and then the installed version is untouched.
    static func install(_ update: UpdateManager.Update, onlyWiFi: Bool, isRunning: @MainActor (LCAppModel) -> Bool) async throws {
        let app = update.app
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { discard(work) }

        if !update.found.entry.files.isEmpty {
            try await replaceFiles(update, onlyWiFi: onlyWiFi, in: work, isRunning: isRunning)
            return
        }
        let new = try await download(update.found.entry.url, onlyWiFi: onlyWiFi, to: work)
        guard let info = LCAppInfo(bundlePath: new.path) else { throw "lc.appList.infoPlistCannotReadError".loc }
        guard info.bundleIdentifier() == app.appInfo.bundleIdentifier() else { throw "td.updates.differentApp".loc }
        try Task.checkCancellation()
        // it may have been opened during the download
        try await swap(app, for: new, in: work, origin: UpdateOrigin(update.found.entry, after: UpdateOrigin(app.appInfo.updateOrigin)).stored, isRunning: isRunning)
    }

    /// The same website, address, name and saved things, in the WebsiteApp this Tandem came with.
    static func renew(website app: LCAppModel, isRunning: @MainActor (LCAppModel) -> Bool) async throws {
        guard let template = Websites.template else { throw "td.website.missing".loc }
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(folderPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { discard(work) }
        let site = try await Websites.added(app)
        let new = try await unpack(template, to: work)
        try Websites.fill(new, with: site)
        try await swap(app, for: new, in: work, origin: app.appInfo.updateOrigin, isRunning: isRunning)
    }

    /// Puts the unpacked app in the place of the installed one, which is back if anything fails.
    private static func swap(_ app: LCAppModel, for new: URL, in work: URL, origin: [String: String]?, isRunning: @MainActor (LCAppModel) -> Bool) async throws {
        let fm = FileManager.default
        // from here on it can't be opened until the update is done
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
            installed.updateOrigin = origin
            // moving it is one step, and what is in `work` is deleted on the side
            if (try? fm.moveItem(at: old, to: work.appendingPathComponent("old"))) == nil { try? fm.removeItem(at: old) }
            show(installed, insteadOf: app)
        } catch {
            try? UpdateFiles.putBack(old)
            throw error
        }
    }

    /// Only some of the app's files are new. They are downloaded and looked at first, then all swapped, then signed; if
    /// anything fails the old ones are back.
    private static func replaceFiles(_ update: UpdateManager.Update, onlyWiFi: Bool, in work: URL,
                                     isRunning: @MainActor (LCAppModel) -> Bool) async throws {
        let app = update.app, fm = FileManager.default
        var new: [String: URL] = [:]
        for (name, url) in update.found.entry.files {
            var request = URLRequest(url: url)
            request.allowsExpensiveNetworkAccess = !onlyWiFi
            request.allowsConstrainedNetworkAccess = !onlyWiFi
            let (data, response) = try await URLSession.shared.data(for: request)
            if let status = (response as? HTTPURLResponse)?.statusCode, !(200...299).contains(status) { throw "HTTP \(status)" }
            guard GitHubReleases.isLibrary(data) else { throw "td.updates.badFile".loc }
            let file = work.appendingPathComponent(name)
            try data.write(to: file)
            new[name] = file
        }
        try Task.checkCancellation()
        guard !isRunning(app) else { throw UpdateProblem.running(app.displayName) }
        app.isAppRunning = true
        defer { app.isAppRunning = false }

        var old: [URL] = [], places: [URL] = []
        do {
            for place in UpdateLinks.libraries(of: app) {
                guard let file = new[place.lastPathComponent] else { continue }
                old.append(try UpdateFiles.setAside(place))
                try fm.copyItem(at: file, to: place)
                places.append(place)
            }
            guard !old.isEmpty else { throw "td.updates.badFile".loc }
            // only what isn't signed yet
            for folder in Set(places.map { $0.deletingLastPathComponent() }) { try await LCUtils.signTweaks(tweakFolderUrl: folder) }
            let isSigned = places.allSatisfy { checkCodeSignature(($0.path as NSString).utf8String) }
            // without a certificate there is nothing to sign with, for the whole app too
            guard isSigned || LCSharedUtils.certificatePassword() == nil else { throw "lc.common.error".loc }
            app.appInfo.updateOrigin = UpdateOrigin(update.found.entry, after: UpdateOrigin(app.appInfo.updateOrigin)).stored
            app.appInfo.installationDate = Date.now
            old.forEach { try? fm.removeItem(at: $0) }
        } catch {
            old.forEach { try? UpdateFiles.putBack($0) }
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

        let app = try await unpack(ipa, to: work)
        try? fm.removeItem(at: ipa)
        return app
    }

    private static func unpack(_ ipa: URL, to work: URL) async throws -> URL {
        let from = ipa.path, to = work.path
        let result = await Task.detached(priority: .utility) {
            extract(from, to, Progress.discreteProgress(totalUnitCount: 100))
        }.value
        guard result == 0 else { throw "lc.appList.urlFileIsNotIpaError".loc }
        let payload = work.appendingPathComponent("Payload")
        guard let name = try FileManager.default.contentsOfDirectory(atPath: payload.path).first(where: { $0.hasSuffix(".app") }) else {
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
