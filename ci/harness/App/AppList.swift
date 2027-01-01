// The real list of apps (LCAppListViewController, LCAppGrid) with what Tandem puts above it (AboveApps), over stand-in apps. A tap on
// "More", "Fewer", "None" and "Page" changes what stands above or opens a page over it.
import Combine
import SwiftUI
import UIKit

struct AppListScreen: View {
    @StateObject private var scene = SceneDelegate()
    @StateObject private var downloads = DownloadHelper()

    // each test begins with the grid
    init() { LCUtils.appGroupUserDefault.removeObject(forKey: "LCAppListLayout") }

    var body: some View {
        TabView {
            LCAppListView().ignoresSafeArea(.container).tabItem { Label("Apps", systemImage: "square.stack.3d.up.fill") }
            Text("Another page").tabItem { Label("Settings", systemImage: "gear") }
        }
        .environmentObject(DataManager.shared.model)
        .environmentObject(scene)
        .environmentObject(downloads)
    }
}

/// In the place of UpdateManager.swift's: rows with a button each, and one that opens a sheet.
struct UpdatesSection: View {
    let onProblem: (String) -> Void
    @ObservedObject private var manager = UpdateManager.shared
    @State private var asks = false

    var body: some View {
        if manager.rows > 0 {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Updates").font(.title3.bold())
                    Spacer()
                    Button("Sheet") { asks = true }
                }
                ForEach(1...manager.rows, id: \.self) { row in
                    HStack(spacing: 12) {
                        Text("Row \(row)")
                        Text("Needs Wi-Fi and WireGuard. Tandem closes for a moment, and a message tells you when it is ready.")
                            .font(.footnote).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("Update \(row)") { manager.pressed += " \(row)" }.buttonStyle(.bordered)
                    }
                }
                Text(manager.pressed)
                Button("Fail") { onProblem("It didn't work") }
            }
            .sheet(isPresented: $asks) { Button("Close the sheet") { asks = false } }
            .padding(.horizontal)
            .padding(.top)
        }
    }
}

@MainActor final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()
    @Published var rows = 1
    @Published var pressed = "pressed"
}
@MainActor final class RenewalStatus: ObservableObject { static let shared = RenewalStatus() }
@MainActor final class OwnInstallNotice: ObservableObject { static let shared = OwnInstallNotice() }
@MainActor final class BackupAuto: ObservableObject { static let shared = BackupAuto() }

final class DownloadHelper: ObservableObject {}

final class SharedModel: ObservableObject {
    static let isPhone = true
    enum AppRequest { case nothing }
    @Published var apps = (["More", "Fewer", "None", "Page"] + (1...36).map { "App \($0)" }).map(LCAppModel.init)
    @Published var hiddenApps: [LCAppModel] = []
    @Published var isHiddenAppUnlocked = false
    @Published var appRequest: AppRequest?
    @Published var multiLCStatus = 0
    let canEditAppGrid = true
    func gridOrder(hidden: Bool) -> LCAppGridOrder { LCAppGridOrder(hidden: hidden, defaults: .standard, canWrite: false) }
}

final class DataManager {
    static let shared = DataManager()
    let model = SharedModel()
}

@MainActor protocol LCAppModelDelegate: AnyObject {
    func appDidLaunch()
    func closeNavigationView()
}

struct LCContainer { let name = "Default" }

final class LCAppModel: NSObject, ObservableObject {
    let displayName: String
    let appInfo: LCAppInfo
    @Published var isSigningInProgress = false
    @Published var signProgress = 0.0
    @Published var isAppRunning = false
    @Published var uiSelectedContainer: LCContainer? = LCContainer()
    @Published var uiRemark: String?
    let version = "1.0"
    let uiIsShared = false, uiIsJITNeeded = false, uiIs32bit = false, uiIsLocked = false
    weak var delegate: LCAppModelDelegate?
    var bundleIdentifier: String { displayName }
    init(_ name: String) {
        displayName = name
        appInfo = LCAppInfo(name: name)
        super.init()
    }
}

extension LCAppInfo {
    var relativeBundlePath: String! { name }
    var installationDate: Date? { nil }
    var lastLaunched: Date? { nil }
    func bundlePath() -> String! { name }
}

enum BuiltInSideStoreAppInfo { static let shared = LCAppInfo(name: "Updater") }

extension LCUtils {
    static func openSideStore(delegate: LCAppModelDelegate?) {}
    static func authenticateUser() async throws -> Bool { true }
}

extension UserDefaults { static func sideStoreExist() -> Bool { true } }

extension String { func localizeWithFormat(_ values: CVarArg...) -> String { self } }

extension UINavigationBar { func attachProgressView(_ view: UIProgressView) {} }

extension LCAppListViewController {
    func launch(_ model: LCAppModel) {
        let manager = UpdateManager.shared
        switch model.displayName {
        case "More": manager.rows += 1
        case "Fewer": manager.rows -= 1
        case "None": manager.rows = 0
        case "Page": navigationController?.pushViewController(UIHostingController(rootView: Text("A page")), animated: true)
        default: manager.pressed += " " + model.displayName
        }
    }
    func menu(for model: LCAppModel) -> UIMenu { UIMenu(children: [UIAction(title: "Run") { _ in }]) }
    func handleAppRequest() {}
    func chooseIPA() {}
    func startInstallFromUrl() async {}
    func promptForLink(_ link: String = "") async {}
    func askForWebsite() {}
    func showHelp() {}
    func openSettings(_ model: LCAppModel) {}
    func showError(_ message: String) {
        let alert = UIAlertController(title: message, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
