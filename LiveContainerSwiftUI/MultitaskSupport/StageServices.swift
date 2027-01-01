//
//  StageServices.swift
//  Tandem
//
//  What full screen multitasking needs from the rest of Tandem: opening an app again, how an app that ended was doing,
//  and the small window. Kept out of Stage, which ci/harness builds on its own.
//

import AVKit
import UIKit

@available(iOS 16.0, *)
@MainActor enum StageServices {
    static func install() {
        let stage = StageManager.shared
        if let app = UserDefaults.standard.string(forKey: "TDOpensInTandem") {
            UserDefaults.standard.removeObject(forKey: "TDOpensInTandem")
            TandemLog.write("stage: \(app) was asked for while Tandem wasn't running, it opens inside")
        }
        stage.reopening = StageReopening(remembers: { model($0) != nil }, open: openAgain, lastSeen: lastSeen)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            stage.smallWindow = StageSmallWindow(
                start: { PiPManager.shared.startPiP(withVC: $0.appSceneVC) },
                stop: { PiPManager.shared.stopPiP(restore: $0) })
        }
    }

    /// Nil for an app that isn't there any more, and for those that must not open by themselves: a locked or hidden one
    /// asks for Face ID, and one that needs JIT asks for help from outside.
    private static func model(_ bundle: String) -> LCAppModel? {
        let shared = DataManager.shared.model
        guard let found = shared.apps.first(where: { $0.appInfo.relativeBundlePath == bundle }) else { return nil }
        let info = found.appInfo
        return info.isLocked || info.isHidden || info.isJITNeeded || info.is32bit ? nil : found
    }

    private static func openAgain(_ bundle: String, _ uuid: String) async -> Bool {
        guard let app = model(bundle), app.appInfo.containers.contains(where: { $0.folderName == uuid }) else { return false }
        do {
            try await app.runApp(multitask: true, containerFolderName: uuid)
            return true
        } catch {
            TandemLog.write("stage: \(app.displayName) did not open again: \(error.localizedDescription)")
            return false
        }
    }

    private static func lastSeen(_ uuid: String) -> StageLastSeen? {
        guard let state = Self.state(of: uuid), state.alive > 0 else { return nil }
        return StageLastSeen(
            alive: Date(timeIntervalSince1970: state.alive),
            background: state.background > 0 ? Date(timeIntervalSince1970: state.background) : nil,
            isPlaying: state.playing != 0, files: Int(state.marked), memory: Int(state.memory))
    }

    /// What the app in this container last wrote down.
    static func state(of uuid: String) -> TDAppState? {
        for folder in [LCPath.dataPath, LCPath.lcGroupDataPath] {
            let file = folder.appendingPathComponent(uuid).appendingPathComponent(TD_APP_STATE_FILE)
            guard let data = try? Data(contentsOf: file), data.count >= MemoryLayout<TDAppState>.size else { continue }
            var state = TDAppState()
            withUnsafeMutableBytes(of: &state) { _ = data.copyBytes(to: $0) }
            if state.magic == UInt32(TD_APP_STATE_MAGIC) { return state }
        }
        return nil
    }
}

/// The page of memory an open app shares with Tandem (TDAppState.h). Looking at it costs nothing, where reading the file
/// did, 4 times a second.
private final class SharedState {
    let page: UnsafeMutablePointer<TDAppState>

    init?(_ file: URL) {
        let size = MemoryLayout<TDAppState>.size
        let handle = open(file.path, O_RDWR)
        guard handle >= 0 else { return nil }
        defer { close(handle) }
        var info = stat()
        // the app makes it this long before it writes in it
        guard fstat(handle, &info) == 0, Int(info.st_size) >= size,
              let found = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_SHARED, handle, 0), found != MAP_FAILED else { return nil }
        page = found.assumingMemoryBound(to: TDAppState.self)
    }

    deinit { munmap(page, MemoryLayout<TDAppState>.size) }

    var isWritten: Bool { page.pointee.magic == UInt32(TD_APP_STATE_MAGIC) }
}

private var sharedStateKey: UInt8 = 0

@available(iOS 16.0, *)
extension AppSceneViewController {
    /// Nil until the app has made it, the very first time it is opened.
    @MainActor private var sharedState: SharedState? {
        if let known = objc_getAssociatedObject(self, &sharedStateKey) as? SharedState { return known }
        guard let uuid: String = dataUUID else { return nil }
        for folder in [LCPath.dataPath, LCPath.lcGroupDataPath] {
            guard let found = SharedState(folder.appendingPathComponent(uuid).appendingPathComponent(TD_APP_STATE_FILE)) else { continue }
            objc_setAssociatedObject(self, &sharedStateKey, found, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            return found
        }
        return nil
    }

    /// Before its process runs: what the last one wrote isn't about this one.
    @MainActor func startedAnew() { sharedState?.page.pointee.magic = 0 }

    @MainActor var appStatusBar: StageBar {
        guard let state = sharedState, state.isWritten else { return StageBar(0) }
        return StageBar(state.page.pointee.bar)
    }

    /// Whether the app has its first screen up. Nil while it hasn't said anything yet.
    @MainActor var hasDrawn: Bool? {
        guard let state = sharedState, state.isWritten else { return nil }
        return state.page.pointee.ready != 0
    }

    /// Whether it says that it is playing something. Nil while it hasn't said anything yet.
    @MainActor var isPlaying: Bool? {
        guard let state = sharedState, state.isWritten, state.page.pointee.alive > 0 else { return nil }
        return state.page.pointee.playing != 0
    }

    /// A website plays in a process of iOS's own, so nobody here knows whether it does.
    @MainActor var saysWhenItPlays: Bool {
        guard let app: String = bundleId else { return false }
        return ![LCPath.bundlePath, LCPath.lcGroupBundlePath].contains {
            NSDictionary(contentsOf: $0.appendingPathComponent(app).appendingPathComponent("Info.plist"))?["TDWebsiteAddress"] != nil
        }
    }

    /// Seconds of processor time since it was opened.
    @MainActor var workSoFar: Double? {
        guard let state = sharedState, state.isWritten else { return nil }
        return state.page.pointee.work
    }

    /// For the log: whether a tap on what it plays, outside Tandem, opens Tandem (TDNowPlaying.m).
    @MainActor var playerNote: String {
        guard let state = sharedState, state.isWritten, state.page.pointee.player != 0 else { return "" }
        let said = state.page.pointee.player
        let parts = [said & UInt32(TD_PLAYER_TOLD) != 0 ? "its player" : nil, said & UInt32(TD_PLAYER_WEB) != 0 ? "its page's player" : nil].compactMap { $0 }
        return parts.isEmpty ? ", iOS can't be told whose player it is" : ", \(parts.joined(separator: " and ")) opens Tandem"
    }

    /// For the log: where the time went while it started.
    @MainActor var startNote: String {
        guard let state = sharedState, state.isWritten else { return "" }
        let page = state.page.pointee
        guard page.born > 0, page.begun >= page.born, page.loaded >= page.begun, page.drawn >= page.loaded else { return "" }
        return String(format: ": %.1f until Tandem's part ran, %.1f to load it, %.1f until it drew", page.begun - page.born, page.loaded - page.begun, page.drawn - page.loaded)
    }

    /// An app nobody sees looks less often how it wants its status bar.
    @MainActor func setHidden(_ isHidden: Bool) {
        guard let state = sharedState, state.isWritten else { return }
        state.page.pointee.hidden = isHidden ? 1 : 0
    }
}
