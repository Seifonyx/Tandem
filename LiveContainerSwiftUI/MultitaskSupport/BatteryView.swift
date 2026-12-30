//
//  BatteryView.swift
//  Tandem
//
//  Settings: which apps may rest while another one is on screen (StageRest).
//

import SwiftUI

@available(iOS 16.0, *)
struct BatteryView: View {
    @ObservedObject private var model = DataManager.shared.model
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @State private var chosen = Set(UserDefaults.standard.stringArray(forKey: StageRest.key) ?? [])

    var body: some View {
        List {
            Section {
                ForEach(model.apps + (model.isHiddenAppUnlocked ? model.hiddenApps : []), id: \.self) { app in
                    Toggle(isOn: rests(app)) {
                        HStack(spacing: 12) {
                            IconImageView(icon: app.appInfo.iconIsDarkIcon(darkModeIcon)).frame(width: 36, height: 36)
                            Text(app.displayName)
                        }
                    }
                }
            } header: {
                Text("td.battery.header".loc)
            } footer: {
                Text("td.battery.about".loc)
            }
        }
        .navigationTitle("td.battery.title".loc)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func rests(_ app: LCAppModel) -> Binding<Bool> {
        let id: String = app.appInfo.relativeBundlePath
        return Binding(get: { chosen.contains(id) }, set: {
            if $0 { chosen.insert(id) } else { chosen.remove(id) }
            UserDefaults.standard.set(chosen.sorted(), forKey: StageRest.key)
            TandemLog.write("battery: \(app.displayName) \($0 ? "may rest" : "goes on working")")
        })
    }
}
