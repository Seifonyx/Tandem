//
//  HomeScreenView.swift
//  Tandem
//
//  Icons on the Home Screen: tick the apps, and all of them come at once with their own names and icons.
//

import SwiftUI

struct HomeScreenView: View {
    private static let key = "TDHomeScreenApps"

    /// Ticked on top of those that are there already.
    var adding: String?
    @ObservedObject private var model = DataManager.shared.model
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) private var darkModeIcon = false
    @State private var ticked: Set<String> = []
    @State private var isAsking = false
    @State private var isHandedOver = false
    @State private var profile = URL(string: "about:blank")!
    @State private var problem = ""

    var body: some View {
        List {
            Section {
                Button(action: hand) {
                    Label("td.home.put".loc, systemImage: "plus.app").font(.headline)
                }
                .disabled(chosen.isEmpty)
                if isHandedOver {
                    Button(action: openSettings) { Label("td.home.settings".loc, systemImage: "gear").font(.headline) }
                }
            } footer: {
                Text(problem.isEmpty ? "td.home.steps".loc : problem).foregroundStyle(problem.isEmpty ? Color.secondary : Color.red)
            }
            Section {
                ForEach(model.apps, id: \.self) { app in
                    Button { toggle(app.appInfo.relativeBundlePath) } label: {
                        HStack(spacing: 12) {
                            IconImageView(icon: app.appInfo.iconIsDarkIcon(darkModeIcon)).frame(width: 40, height: 40)
                            Text(app.displayName).foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: isTicked(app) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isTicked(app) ? Color.accentColor : Color.secondary)
                        }
                    }
                    .accessibilityAddTraits(isTicked(app) ? .isSelected : [])
                }
            } footer: {
                Text("td.home.apps.about".loc)
            }
            if #available(iOS 17.0, *) {
                Section {
                    Label("td.home.widget".loc, systemImage: "square.grid.2x2")
                } footer: {
                    Text("td.home.widget.about".loc)
                }
            }
        }
        .navigationTitle("td.home.title".loc)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard ticked.isEmpty else { return }
            let before = UserDefaults.standard.stringArray(forKey: Self.key)
            // the first time from the settings: all of them
            ticked = Set(before ?? (adding == nil ? model.apps.map { $0.appInfo.relativeBundlePath as String } : []))
            if let adding { ticked.insert(adding) }
        }
        .fullScreenCover(isPresented: $isAsking, onDismiss: {
            isHandedOver = true
            // the last step is there, so nobody has to come back here for it
            openSettings()
        }) { SafariView(url: $profile).ignoresSafeArea() }
    }

    private var chosen: [LCAppModel] { model.apps.filter(isTicked) }

    private func isTicked(_ app: LCAppModel) -> Bool { ticked.contains(app.appInfo.relativeBundlePath) }

    private func toggle(_ id: String) {
        if ticked.contains(id) { ticked.remove(id) } else { ticked.insert(id) }
    }

    private func hand() {
        do {
            let style: GeneratedIconStyle = darkModeIcon ? .Dark : .Light
            let icons = chosen.compactMap { app -> HomeScreenProfile.Icon? in
                var about = AppWidgets.describe(app)
                if let container = app.uiSelectedContainer?.folderName { about.container = container }
                // as large as the Home Screen shows it, so that many fit
                guard let image = app.appInfo.generateLiveContainerWrappedIcon(with: style),
                      let png = (image.preparingThumbnail(of: CGSize(width: 180, height: 180)) ?? image).pngData() else { return nil }
                return HomeScreenProfile.Icon(id: about.id, name: about.name, png: png, link: WidgetAction.open.link(about))
            }
            let data = try HomeScreenProfile.make(icons)
            guard let url = URL(string: "data:application/x-apple-aspen-config;base64,\(data.base64EncodedString())") else { return }
            UserDefaults.standard.set(chosen.map { $0.appInfo.relativeBundlePath as String }, forKey: Self.key)
            TandemLog.write("home screen: \(icons.count) icons handed to iOS, \(data.count / 1024) KB")
            problem = ""
            profile = url
            isAsking = true
        } catch {
            problem = error.localizedDescription
        }
    }

    /// iOS lists the profile at the top of its settings.
    private func openSettings() {
        guard let top = URL(string: "App-prefs:"), let own = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(top) { isOpened in
            TandemLog.write("home screen: settings opened: \(isOpened)")
            if !isOpened { UIApplication.shared.open(own) }
        }
    }
}
