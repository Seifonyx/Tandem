//
//  TandemLog.swift
//  Tandem
//
//  Documents/Tandem/tandem.log: what Tandem did, one line each, so a check on the phone can be read afterwards. App
//  names and what happened to them, nothing from inside an app. Kept under 512 KB.
//

import AVFoundation
import Foundation
import UIKit

@objc public class TandemLog: NSObject {
    private static let queue = DispatchQueue(label: "tandem.log", qos: .utility)
    private static let limit = 512 * 1024
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private static var url: URL {
        LCPath.docPath.appendingPathComponent("Tandem", isDirectory: true).appendingPathComponent("tandem.log")
    }

    @objc public static func write(_ message: String) {
        let now = Date()
        queue.async {
            let line = Data("\(clock.string(from: now)) \(message)\n".utf8)
            let file = url
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let handle = try? FileHandle(forWritingTo: file) else {
                try? line.write(to: file)
                return
            }
            defer { try? handle.close() }
            if let size = try? handle.seekToEnd(), size > limit {
                try? handle.truncate(atOffset: 0)
                try? handle.seek(toOffset: 0)
            }
            try? handle.write(contentsOf: line)
        }
    }

    /// Logs the start, and every time Tandem goes to and from the background or another app takes over the sound.
    @MainActor static func start() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["TDBuild"] as? String ?? "?"
        write("start: Tandem \(version) build \(build), iOS \(UIDevice.current.systemVersion)")
        let center = NotificationCenter.default
        let events: [(Notification.Name, String)] = [
            (UIApplication.didEnterBackgroundNotification, "Tandem in the background"),
            (UIApplication.willEnterForegroundNotification, "Tandem back on screen"),
            (UIApplication.didReceiveMemoryWarningNotification, "memory warning"),
            (AVAudioSession.silenceSecondaryAudioHintNotification, "sound of another app changed"),
        ]
        for (name, message) in events {
            center.addObserver(forName: name, object: nil, queue: nil) { _ in
                // another process answers that, and coming back on screen shouldn't wait for it
                DispatchQueue.global(qos: .utility).async {
                    write("app: \(message), other sound playing: \(AVAudioSession.sharedInstance().isOtherAudioPlaying)")
                }
            }
        }
    }
}
