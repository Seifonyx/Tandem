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
            isPlaying: state.playing != 0, files: Int(state.marked))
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

@available(iOS 16.0, *)
extension AppSceneViewController {
    @MainActor var appStatusBar: StageBar {
        guard let uuid: String = dataUUID, let state = StageServices.state(of: uuid) else { return StageBar(0) }
        return StageBar(state.bar)
    }
}
