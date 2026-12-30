
// MARK: - Tandem

/// Writes down how each renewal ended, for the line above Tandem's apps, and says so when nobody was looking: a renewal that failed at
/// once, one that never came the next day. Added by ci/updater/changes.py.
enum TandemReport
{
    private static let failed = "td.renewal.failed", missed = "td.renewal.missed"

    private static var place: URL?
    {
        Bundle.main.altstoreAppGroup.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?
            .appendingPathComponent("TandemUpdater/renewals.json")
    }

    static func write(_ error: Error?) async
    {
        // stopped by the person or by Shortcuts: that says nothing about the renewal
        if error is CancellationError { return }
        let now = Date().timeIntervalSince1970
        let before = self.place.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        // a newer Tandem that couldn't be installed is followed by a renewal: that is one go, not two
        let last = [before["done"], before["earlier"]].compactMap { $0 as? Double }.first { now - $0 > 3600 }
        var report: [String: Any] = ["tried": now, "isDone": error == nil]
        report["done"] = error == nil ? now : before["done"]
        report["earlier"] = last
        report["reason"] = error.map { String($0.localizedDescription.prefix(300)) }
        do { if let place = self.place { try JSONSerialization.data(withJSONObject: report).write(to: place, options: .atomic) } }
        catch { debugLog("[Tandem] report: can't be written: \(error)") }
        debugLog("[Tandem] report: \(error == nil ? "renewed" : "not renewed")")

        let center = UNUserNotificationCenter.current()
        if let error
        {
            let isSeen = await MainActor.run { UIApplication.shared.applicationState == .active }
            if !isSeen { self.tell(self.failed, NSLocalizedString("Not every app was renewed", comment: ""), error.localizedDescription, after: 1) }
            return
        }
        center.removeDeliveredNotifications(withIdentifiers: [self.failed, self.missed])
        center.removePendingNotificationRequests(withIdentifiers: [self.failed, self.missed])
        // only for someone who has it renewed every day
        guard let last, now - last > 12 * 3600, now - last < 36 * 3600 else { return }
        self.tell(self.missed, NSLocalizedString("Tandem wasn't renewed today", comment: ""),
                  NSLocalizedString("The daily renewal didn't run. It works for some more days. Check the automation in Shortcuts, or open Tandem's updater and refresh.", comment: ""), after: 30 * 3600)
    }

    private static func tell(_ id: String, _ title: String, _ body: String, after seconds: TimeInterval)
    {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: false)))
    }
}
