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

    private struct Picked: Identifiable { let file: URL; var id: URL { file } }

    var body: some View {
        List {
            switch manager.step {
            case .idle: start
            case .working(let title, let part): working(title, part)
            case .made(_, let size): made(size)
            case .opened(let about): opened(about)
            case .restored(let text): restored(text)
            case .failed(let text): failed(text)
            }
        }
        .navigationTitle("td.backup.title".loc)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isStuck)
        .sheet(isPresented: $asksForNew) { BackupPasswordView(isNew: true) { manager.make($0) } }
        .sheet(item: $picked) { picked in BackupPasswordView(isNew: false) { manager.open(picked.file, $0) } }
    }

    private var isStuck: Bool {
        switch manager.step {
        case .working, .restored: return true
        default: return false
        }
    }

    @ViewBuilder private var start: some View {
        Section {
            Button { asksForNew = true } label: { Label("td.backup.make".loc, systemImage: "externaldrive.badge.plus").font(.headline) }
        } header: {
            Text(manager.last.map { String(format: "td.backup.last %@".loc, $0.formatted(date: .abbreviated, time: .shortened)) } ?? "td.backup.never".loc)
        } footer: {
            Text("td.backup.make.about".loc)
        }
        Section {
            Toggle("td.backup.remind".loc, isOn: $manager.reminds)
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
                    Text(isNew ? "td.backup.password.about".loc : "td.backup.password.ask".loc)
                }
                if isNew, !again.isEmpty, password != again {
                    Text("td.backup.password.differ".loc).foregroundStyle(.orange)
                }
            }
            .navigationTitle(isNew ? "td.backup.make".loc : "td.backup.restore".loc)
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
