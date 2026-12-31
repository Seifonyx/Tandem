//
//  BackupView.swift
//  Tandem
//
//  Settings: everything in one file, and back again.
//

import SwiftUI

struct BackupView: View {
    @ObservedObject private var manager = BackupManager.shared
    @State private var asksForNew = false
    @State private var picked: Picked?
    @ObservedObject private var auto = BackupAuto.shared
    @State private var asksForAuto = false
    @State private var newPassword: String?
    @State private var problem: String?

    private struct Picked: Identifiable { let file: URL; var isTest = false; var id: URL { file } }

    var body: some View {
        List {
            switch manager.step {
            case .idle: start
            case .working(let title, let part): working(title, part)
            case .made(_, let size): made(size)
            case .opened(let about): opened(about)
            case .tested(let about, let signIns): tested(about, signIns)
            case .restored(let text): restored(text)
            case .failed(let text): failed(text)
            }
        }
        .navigationTitle("td.backup.title".loc)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isStuck)
        .sheet(isPresented: $asksForNew) { BackupPasswordView(isNew: true) { manager.make($0) } }
        .sheet(isPresented: $asksForAuto, onDismiss: {
            // not before the password's page is gone: iOS's window would go with it
            guard let password = newPassword else { return }
            newPassword = nil
            pickFolder { try await auto.turnOn(password, $0) }
        }) {
            BackupPasswordView(isNew: true, title: "td.backup.auto".loc, about: "td.backup.auto.password".loc) { newPassword = $0 }
        }
        .alert("lc.common.error".loc, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("lc.common.ok".loc) {}
        } message: {
            Text(problem ?? "")
        }
        .sheet(item: $picked) { picked in
            BackupPasswordView(isNew: false, title: picked.isTest ? "td.backup.test".loc : "td.backup.restore".loc) {
                if picked.isTest { manager.test(picked.file, $0) } else { manager.open(picked.file, $0) }
            }
        }
    }

    private var isStuck: Bool {
        switch manager.step {
        case .working, .restored: return true
        default: return false
        }
    }

    private func pickFolder(_ use: @escaping (URL) async throws -> Void) {
        FilePick.folder { folder in
            guard let folder else { return }
            Task { do { try await use(folder) } catch { problem = error.localizedDescription } }
        }
    }

    @ViewBuilder private var automatic: some View {
        Section {
            Toggle("td.backup.auto".loc, isOn: Binding(get: { auto.isOn }, set: { if $0 { asksForAuto = true } else { auto.turnOff() } }))
            if auto.isOn {
                Button { pickFolder { try await auto.change($0) } } label: {
                    HStack {
                        Text("td.backup.auto.folder".loc).foregroundStyle(.primary)
                        Spacer()
                        Text(auto.folderName).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                now
            }
        } footer: {
            Text("td.backup.auto.about".loc)
        }
    }

    @ViewBuilder private var now: some View {
        switch auto.step {
        case .copying(let done, let all): moving(String(format: "td.backup.auto.copying %@ %@".loc, String(done), String(all)), all > 0 ? Double(done) / Double(all) : 0)
        case .waiting(let app): moving(app.map { String(format: "td.backup.auto.waiting %@".loc, $0) } ?? "td.backup.auto.waiting".loc, nil)
        case .packing(let part): moving("td.backup.auto.packing".loc, part)
        case .idle:
            if let trouble = auto.trouble {
                Label(trouble.text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.subheadline)
                if trouble == .key { Button("td.backup.auto.again".loc) { asksForAuto = true } }
                else if trouble != .folder, trouble != .cloud { Button("td.backup.auto.tryNow".loc) { auto.tryNow() } }
            } else if let last = auto.last {
                Label(String(format: "td.backup.auto.last %@ %@".loc, last.formatted(date: .abbreviated, time: .shortened), ByteCountFormatter.string(fromByteCount: auto.lastSize, countStyle: .file)),
                      systemImage: "checkmark.circle").foregroundStyle(.secondary).font(.subheadline)
            }
        }
    }

    private func moving(_ text: String, _ part: Double?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text).font(.subheadline)
            if let part { ProgressView(value: min(max(part, 0), 1)) }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var start: some View {
        automatic
        Section {
            Button { asksForNew = true } label: { Label("td.backup.make".loc, systemImage: "externaldrive.badge.plus").font(.headline) }
        } header: {
            Text(manager.last.map { String(format: "td.backup.last %@".loc, $0.formatted(date: .abbreviated, time: .shortened)) } ?? "td.backup.never".loc)
        } footer: {
            Text("td.backup.make.about".loc)
        }
        if !auto.isOn {
            Section {
                Toggle("td.backup.remind".loc, isOn: $manager.reminds)
            }
        }
        Section {
            Button { manager.choose { picked = Picked(file: $0, isTest: true) } } label: { Label("td.backup.test".loc, systemImage: "checkmark.shield") }
        } footer: {
            Text("td.backup.test.about".loc)
        }
        Section {
            Button { manager.choose { picked = Picked(file: $0) } } label: { Label("td.backup.restore".loc, systemImage: "arrow.counterclockwise") }
        } footer: {
            Text("td.backup.restore.about".loc)
        }
    }

    private func working(_ title: String, _ part: Double) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                ProgressView(value: part)
                Text("td.backup.stay".loc).font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            Button("lc.common.cancel".loc, role: .cancel) { manager.cancel() }
        }
    }

    private func made(_ size: Int64) -> some View {
        Section {
            Button { manager.save() } label: { Label("td.backup.save".loc, systemImage: "folder").font(.headline) }
            Button("td.backup.throwAway".loc, role: .destructive) { manager.throwAway() }
        } header: {
            Text(String(format: "td.backup.made %@".loc, ByteCountFormatter.string(fromByteCount: size, countStyle: .file)))
        } footer: {
            Text("td.backup.save.about".loc)
        }
    }

    @ViewBuilder private func opened(_ about: BackupAbout) -> some View {
        Section {
            Button("td.backup.restore.now".loc, role: .destructive) { manager.restore() }.font(.headline)
            Button("lc.common.cancel".loc, role: .cancel) { manager.close() }
        } header: {
            Text(String(format: "td.backup.from %@ %@".loc, about.made.formatted(date: .abbreviated, time: .shortened), ByteCountFormatter.string(fromByteCount: about.bytes, countStyle: .file)))
        } footer: {
            Text("td.backup.restore.warning".loc)
        }
        apps(about)
    }

    @ViewBuilder private func tested(_ about: BackupAbout, _ signIns: Int) -> some View {
        Section {
            Label("td.backup.tested".loc, systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            Button("lc.common.ok".loc) { manager.close() }
        } header: {
            Text(String(format: "td.backup.from %@ %@".loc, about.made.formatted(date: .abbreviated, time: .shortened), ByteCountFormatter.string(fromByteCount: about.bytes, countStyle: .file)))
        } footer: {
            Text(String(format: "td.backup.tested.about %@ %@".loc, String(about.apps.count), String(signIns)))
        }
        apps(about)
    }

    private func apps(_ about: BackupAbout) -> some View {
        Section {
            ForEach(Array(about.apps.enumerated()), id: \.offset) { _, app in
                HStack {
                    Text(app.name)
                    Spacer()
                    Text(app.version).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("td.backup.apps".loc)
        }
    }

    private func restored(_ text: String) -> some View {
        Section {
            Label("td.backup.restored".loc, systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
            Button("td.backup.startAnew".loc) { manager.startAnew() }.font(.headline)
        } footer: {
            Text(text)
        }
    }

    private func failed(_ text: String) -> some View {
        Section {
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Button("lc.common.ok".loc) { manager.close() }
        } footer: {
            Text("td.backup.failed.about".loc)
        }
    }
}

private struct BackupPasswordView: View {
    let isNew: Bool
    var title = "td.backup.make".loc
    var about = "td.backup.password.about".loc
    let then: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var again = ""

    private var isReady: Bool { isNew ? password.count >= BackupLock.shortest && password == again : !password.isEmpty }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    SecureField("td.backup.password".loc, text: $password).textContentType(isNew ? .newPassword : .password)
                    if isNew { SecureField("td.backup.password.again".loc, text: $again).textContentType(.newPassword) }
                } footer: {
                    Text(isNew ? about : "td.backup.password.ask".loc)
                }
                if isNew, !again.isEmpty, password != again {
                    Text("td.backup.password.differ".loc).foregroundStyle(.orange)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("lc.common.cancel".loc) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("lc.common.continue".loc) {
                        dismiss()
                        then(password)
                    }
                    .disabled(!isReady)
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
