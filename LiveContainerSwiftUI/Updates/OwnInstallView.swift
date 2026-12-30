//
//  OwnInstallView.swift
//  Tandem
//
//  Says above the apps how Tandem's own update ended (WidgetShared/OwnInstall.swift).
//

import SwiftUI
import UserNotifications

@MainActor
final class OwnInstallNotice: ObservableObject {
    static let shared = OwnInstallNotice()
    @Published private(set) var outcome: OwnInstall.Outcome?
    private var logged: OwnInstall.Outcome?
    private init() {}

    /// Each time Tandem comes on screen. While iOS is still at it, again every few seconds.
    func look() {
        guard let group: URL = LCSharedUtils.appGroupPath(), let began = OwnInstall.read(in: group),
              let here = OwnInstall.place(of: Bundle.main.bundlePath) else { return }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        outcome = began.outcome(here: here, running: version, now: Date())
        if outcome != logged {
            logged = outcome
            TandemLog.write("updater: installing Tandem \(began.version): \(outcome.map { "\($0)" } ?? "too long ago")")
        }
        if outcome == .running {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                // still the same process: iOS closes this one when the new one is in
                if self?.outcome == .running { self?.look() }
            }
            return
        }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: OwnInstall.notifications)
        center.removeDeliveredNotifications(withIdentifiers: OwnInstall.notifications)
        // what is on screen now stays there until it is tapped away
        OwnInstall.forget(in: group)
    }

    func close() { outcome = nil }
}

struct OwnInstallRow: View {
    @ObservedObject private var notice = OwnInstallNotice.shared

    var body: some View {
        if let outcome = notice.outcome {
            HStack(spacing: 12) {
                symbol(outcome)
                    .font(.title2)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(outcome)).font(.headline)
                    Text(about(outcome))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if outcome != .running {
                    Button { withAnimation { notice.close() } } label: {
                        Image(systemName: "xmark").font(.footnote.bold()).frame(width: 44, height: 44)
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("lc.common.close".loc)
                }
            }
            .padding(.horizontal)
            .padding(.top)
        }
    }

    @ViewBuilder private func symbol(_ outcome: OwnInstall.Outcome) -> some View {
        switch outcome {
        case .running: ProgressView()
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    private func title(_ outcome: OwnInstall.Outcome) -> String {
        switch outcome {
        case .running: return "td.install.running".loc
        case .done: return "td.install.done".loc
        case .failed: return "td.install.failed".loc
        }
    }

    private func about(_ outcome: OwnInstall.Outcome) -> String {
        switch outcome {
        case .running: return "td.install.running.about".loc
        case .done(let version): return String(format: "td.install.done.about %@".loc, version)
        case .failed(let version): return String(format: "td.install.failed.about %@".loc, version)
        }
    }
}
