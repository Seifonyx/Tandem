//
//  RenewalView.swift
//  Tandem
//
//  One line above the apps: when Tandem was last renewed and until when it opens, or why it wasn't renewed.
//

import SwiftUI

@MainActor
final class RenewalStatus: ObservableObject {
    static let shared = RenewalStatus()
    @Published private(set) var state: Renewal.State?
    /// The next renewal needs it.
    @Published private(set) var isLinkOff = false
    private init() { look() }

    /// Each time Tandem comes on screen: a renewal by Shortcuts happens while nobody looks.
    func look() {
        let isOff = UserDefaults.sideStoreExist() && PhoneLink.isOff
        if isOff != isLinkOff {
            isLinkOff = isOff
            TandemLog.write("updater: WireGuard is \(isOff ? "off" : "on")")
        }
        let folder = LCSharedUtils.appGroupPath()?.appendingPathComponent("TandemUpdater")
        let read = { (name: String) in folder.flatMap { try? Data(contentsOf: $0.appendingPathComponent(name)) } }
        let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }
        let new = Renewal.state(profile: profile, renewals: read("widget_data.json"), report: read("renewals.json"), now: Date())
        guard new != state else { return }
        state = new
        TandemLog.write("updater: \(new.map { "\($0)" } ?? "nothing known about renewals")")
    }
}

struct RenewalRow: View {
    @ObservedObject private var status = RenewalStatus.shared

    var body: some View {
        if let state = status.state {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                switch state {
                case .good(let last, let until):
                    Image(systemName: "checkmark.circle").accessibilityHidden(true)
                    Text(String(format: "td.renewal.good %@ %@".loc, Self.say(last), Self.say(until)))
                case .soon(let until):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(String(format: "td.renewal.soon %@".loc, Self.say(until)))
                case .failed(let at, let why, let until):
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(String(format: "td.renewal.failed %@ %@ %@".loc, Self.say(at), why, Self.say(until)))
                }
                Spacer(minLength: 8)
                if !state.isGood, UserDefaults.sideStoreExist() {
                    Button("td.renewal.open".loc) { LCUtils.openSideStore() }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal)
            .padding(.top, 8)
            if status.isLinkOff {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                    Text("td.renewal.link".loc)
                    Spacer(minLength: 8)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal)
                .padding(.top, 4)
            }
        }
    }

    /// "today at 7:00", in the middle of a sentence.
    private static func say(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        formatter.formattingContext = .middleOfSentence
        return formatter.string(from: date)
    }
}
