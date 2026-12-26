//
//  AppWidgets.swift
//  Tandem
//
//  Tandem's side of the widgets: which apps may be in one, what a tap on one asks for, and when they are drawn anew.
//

import Combine
import UIKit
import WidgetKit

@MainActor
enum AppWidgets {
    /// Nil when the store that installed Tandem gave it no shared container: then there can be no widgets.
    static let shared: URL? = {
        let group: URL? = LCSharedUtils.appGroupPath()
        return group.map(WidgetPlace.folder(in:))
    }()
    private static let leftOutKey = "TDNotInWidgets"
    private static var watching: AnyCancellable?
    private static var redrawing: Task<Void, Never>?
    private static var lastApps: [WidgetApp]?

    static func start() {
        guard #available(iOS 17.0, *), DataManager.shared.model.multiLCStatus != 2 else { return }
        guard shared != nil else {
            log("no shared folder, so no widgets")
            return
        }
        watching = DataManager.shared.model.$apps.debounce(for: .seconds(1), scheduler: RunLoop.main).sink { _ in
            Task { @MainActor in sync() }
        }
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification, Notification.Name("TDAppEnded")] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in
                    sync()
                    redraw()
                }
            }
        }
        // an app wrote something new
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in AppWidgets.redraw() }
        }, WidgetPlace.changed as CFString, nil, .deliverImmediately)
        sync()
        WidgetCenter.shared.getCurrentConfigurations { found in
            let count = (try? found.get().count) ?? 0
            Task { @MainActor in log("\(count) on the screen, \(lastApps?.count ?? 0) apps can be in one") }
        }
    }

    // MARK: which apps

    static func isLeftOut(_ app: LCAppModel) -> Bool {
        (UserDefaults.standard.stringArray(forKey: leftOutKey) ?? []).contains(app.appInfo.relativeBundlePath)
    }

    static func leaveOut(_ app: LCAppModel, _ isOut: Bool) {
        var names = Set(UserDefaults.standard.stringArray(forKey: leftOutKey) ?? [])
        if isOut { names.insert(app.appInfo.relativeBundlePath) } else { names.remove(app.appInfo.relativeBundlePath) }
        UserDefaults.standard.set(names.sorted(), forKey: leftOutKey)
        sync()
        redraw()
    }

    static func canShow(_ app: LCAppModel) -> Bool { !app.appInfo.isLocked && !app.appInfo.isHidden && !isLeftOut(app) }

    static func folder(of app: LCAppModel) -> URL? { shared.flatMap { WidgetPlace.folder(of: app.appInfo.relativeBundlePath, in: $0) } }

    static func describe(_ app: LCAppModel) -> WidgetApp {
        let container = app.uiDefaultDataFolder ?? app.uiContainers.first?.folderName
        return WidgetApp(id: app.appInfo.relativeBundlePath, name: app.displayName, bundleID: app.bundleIdentifier,
                         container: container?.isEmpty == false ? container : nil, version: app.version)
    }

    /// A folder for each app that may be in a widget, and none for the others: an app only writes when it has one, so what a
    /// locked or hidden app shows never gets there.
    static func sync() {
        guard #available(iOS 17.0, *), let shared else { return }
        let fm = FileManager.default
        let apps = DataManager.shared.model.apps.filter(canShow)
        let wanted = apps.map(describe)
        let existing = (try? fm.contentsOfDirectory(atPath: shared.path)) ?? []
        let places = [LCPath.bundlePath, LCPath.lcGroupBundlePath]
        for name in existing where !wanted.contains(where: { $0.id == name }) {
            // still installed, but not in the list at all: the list couldn't be read, and what was chosen for it stays
            let isKnown = (DataManager.shared.model.apps + DataManager.shared.model.hiddenApps).contains { $0.appInfo.relativeBundlePath == name }
            if !isKnown, places.contains(where: { fm.fileExists(atPath: $0.appendingPathComponent(name).path) }) { continue }
            try? fm.removeItem(at: shared.appendingPathComponent(name))
        }
        for (app, description) in zip(apps, wanted) {
            guard let folder = WidgetPlace.folder(of: description.id, in: shared) else { continue }
            let file = folder.appendingPathComponent(WidgetPlace.app)
            if WidgetPlace.read(WidgetApp.self, file) == description { continue }
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                if let icon = app.appInfo.iconIsDarkIcon(false), let small = icon.preparingThumbnail(of: CGSize(width: 180, height: 180)) {
                    try small.pngData()?.write(to: folder.appendingPathComponent(WidgetPlace.icon), options: .atomic)
                }
                // last: from here on the app writes
                try JSONEncoder().encode(description).write(to: file, options: .atomic)
            } catch {
                log("\(description.name) can't be in one: \(error.localizedDescription)")
            }
        }
        if wanted != lastApps {
            lastApps = wanted
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetPlace.allKind)
            log("apps for widgets: \(wanted.map(\.name).joined(separator: ", "))")
        }
    }

    // MARK: drawing

    /// Together, when several apps say something at once.
    static func redraw() {
        guard #available(iOS 17.0, *), redrawing == nil else { return }
        redrawing = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetPlace.kind)
            redrawing = nil
        }
    }

    // MARK: asking an app

    static func tell(_ id: String, _ what: String) {
        guard let shared, let folder = WidgetPlace.folder(of: id, in: shared),
              FileManager.default.fileExists(atPath: folder.appendingPathComponent(WidgetPlace.app).path) else { return }
        try? JSONEncoder().encode(WidgetOrder(what: what, at: Date().timeIntervalSince1970))
            .write(to: folder.appendingPathComponent(WidgetPlace.order), options: .atomic)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(WidgetPlace.command as CFString), nil, nil, true)
    }

    /// From a widget's link: the app is opened by the rest of it.
    static func tell(_ id: String?, encoded: String?) {
        guard let id, let encoded, let data = Data(base64Encoded: encoded), let what = String(data: data, encoding: .utf8),
              case .tell(let known) = WidgetAction(what) else { return }
        log("asked \(id) for \(known.hasPrefix("shortcut:") ? "a shortcut" : known)")
        tell(id, known)
    }

    static func log(_ message: String) { TandemLog.write("widgets: \(message)") }
}
