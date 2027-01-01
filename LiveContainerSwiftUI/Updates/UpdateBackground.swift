//
//  UpdateBackground.swift
//  Tandem
//
//  Updates while Tandem isn't open. iOS picks the moment, usually when the iPhone is charging, and may not pick any: the
//  look when Tandem comes on screen stays. iOS never does it after Tandem was closed in the app switcher, until it is
//  opened again. In practice it never did, so the daily renewal by Shortcuts (SideStoreSupport/SideStore.swift) is the moment that counts.
//

import BackgroundTasks
import UIKit
import UserNotifications

@MainActor
enum UpdateBackground {
    /// Also in Info.plist, where iOS wants it.
    nonisolated static let identifier = "io.github.seifonyx.tandem.updates"

    /// Must be called before the launch is over.
    static func register() {
        let isRegistered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            Task { @MainActor in run(task) }
        }
        guard isRegistered else {
            log("iOS did not accept it")
            return
        }
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in ask() }
        }
        // nothing is left waiting while Tandem is open: an app that runs in its place couldn't answer
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
    }

    /// After every renewal nobody watches. Apart from `register`, which is over when iOS refuses its own way.
    static func followRenewals() {
        NotificationCenter.default.addObserver(forName: Notification.Name("io.github.seifonyx.tandem.renewed"), object: nil, queue: nil) { note in
            // without Wi-Fi the renewal is on its way to Airplane Mode, and apps are too large
            guard let moment = note.object as? Progress, UserDefaults.standard.bool(forKey: UpdateManager.automaticKey), PhoneLink.hasWiFi else { return }
            moment.totalUnitCount = 1
            Task { @MainActor in
                defer { moment.completedUnitCount = 1 }
                // on screen it looks by itself
                guard UIApplication.shared.applicationState != .active else { return }
                // what isn't done when the shortcut is over has half a minute more
                let extra = ExtraTime()
                defer { extra.giveBack() }
                let began = Date()
                log("after the renewal")
                await UpdateManager.shared.updateInBackground(nobodyIsThere: true)
                log(String(format: "done after %.0f s", Date().timeIntervalSince(began)))
            }
        }
    }

    private static func ask() {
        guard UserDefaults.standard.bool(forKey: UpdateManager.automaticKey), DataManager.shared.model.multiLCStatus != 2 else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGProcessingTaskRequest(identifier: identifier)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
        do {
            try BGTaskScheduler.shared.submit(request)
            log("asked iOS for a moment")
        } catch {
            // also when Background App Refresh is off for Tandem
            log("iOS refused: \(error.localizedDescription)")
        }
    }

    private static func run(_ task: BGTask) {
        log("started")
        // the next one first, so that a stop in the middle doesn't end them all
        ask()
        let moment = Moment(task)
        let work = Task { @MainActor in
            await UpdateManager.shared.updateInBackground()
            moment.end("done", success: true)
        }
        // an update being signed can't stop at once: it goes on when iOS lets Tandem run again
        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in moment.end("iOS wanted its time back", success: false) }
        }
    }

    /// Ended exactly once. Too late, and iOS would close Tandem and every app in it.
    private final class Moment {
        private var task: BGTask?

        init(_ task: BGTask) { self.task = task }

        @MainActor func end(_ how: String, success: Bool) {
            guard let task else { return }
            self.task = nil
            log(how)
            task.setTaskCompleted(success: success)
        }
    }

    // MARK: telling

    /// Asked once, on screen, when there is something it could tell.
    static func askToNotify() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        let isAllowed = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        log("notifications allowed: \(isAllowed)")
    }

    static func notify(_ done: [UpdateRules.Done]) async {
        guard let first = done.first else { return }
        let content = UNMutableNotificationContent()
        if done.count == 1 {
            content.title = String(format: "td.updates.done.one %@".loc, first.name)
            content.body = String(format: "td.updates.done.version %@".loc, first.version)
        } else {
            content.title = String(format: "td.updates.done.many %@".loc, String(done.count))
            content.body = UpdateRules.list(done)
        }
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            log("told: \(UpdateRules.list(done))")
        } catch {
            log("could not tell: \(error.localizedDescription)")
        }
    }

    private nonisolated static func log(_ message: String) {
        TandemLog.write("background: \(message)")
    }
}
