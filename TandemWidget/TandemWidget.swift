//
//  TandemWidget.swift
//  Tandem
//
//  One widget for every app in Tandem. The person picks the app; what it shows comes from what the app says about itself
//  (WidgetShared/WidgetRules.swift), or from the app's own card: Cards/<bundle ID>.json here, or one the app wrote.
//

import AppIntents
import SwiftUI
import UserNotifications
import WidgetKit

@main
struct TandemWidgets: WidgetBundle {
    var body: some Widget {
        TandemAppWidget()
        TandemAppsWidget()
    }
}

struct TandemAppWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetPlace.kind, intent: ChooseAppIntent.self, provider: Provider()) { entry in
            EntryView(entry: entry)
        }
        .configurationDisplayName("App in Tandem")
        .description("What an app in Tandem is doing: what it plays, its alerts, its shortcuts, or a part of its screen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular])
    }
}

/// The folder Tandem, its widget and the open apps share. Nil when the store that installed Tandem gave it none.
private let shared: URL? = {
    let group: URL? = LCSharedUtils.appGroupPath()
    return group.map(WidgetPlace.folder(in:))
}()

private func allApps() -> [WidgetApp] { shared.map(WidgetPlace.apps(in:)) ?? [] }

/// iOS asks its widgets again after Tandem was replaced, and nothing else of Tandem runs then: so the widget says that it is done.
private func tellInstalled() async {
    guard let group: URL = LCSharedUtils.appGroupPath(), var began = OwnInstall.read(in: group), began.isTold != true,
          let here = OwnInstall.place(of: Bundle.main.bundlePath),
          case .done(let version)? = began.outcome(here: here, running: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "", now: Date())
    else { return }
    // Tandem still reads it, and says the same above the apps
    began.isTold = true
    began.write(in: group)
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: OwnInstall.notifications)
    center.removeDeliveredNotifications(withIdentifiers: OwnInstall.notifications)
    let content = UNMutableNotificationContent()
    content.title = "Tandem is updated"
    content.body = "Version \(version) is ready. Your apps and what is in them are still there."
    content.sound = .default
    try? await center.add(UNNotificationRequest(identifier: OwnInstall.notifications[0], content: content, trigger: nil))
}

// MARK: choosing

struct TandemApp: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "App"
    static let defaultQuery: TandemAppQuery = TandemAppQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(_ app: WidgetApp) { (id, name) = (app.id, app.name) }
}

struct TandemAppQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [TandemApp] { allApps().filter { identifiers.contains($0.id) }.map(TandemApp.init) }
    func suggestedEntities() async throws -> [TandemApp] { allApps().map(TandemApp.init) }
}

enum ShownContent: String, AppEnum {
    case automatic, song, alerts, piece, shortcuts
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Content"
    static let caseDisplayRepresentations: [ShownContent: DisplayRepresentation] = [
        .automatic: "Automatic", .song: "What it plays", .alerts: "Alerts", .piece: "Part of its screen", .shortcuts: "Shortcuts",
    ]
}

struct ChooseAppIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose an app"
    static let description: IntentDescription = "The app in Tandem this widget is for."

    @Parameter(title: "App") var app: TandemApp?
    @Parameter(title: "Show", default: .automatic) var content: ShownContent
}

// MARK: buttons

/// Asks an open app to do something, without opening Tandem.
struct TellAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Control an app in Tandem"
    static let isDiscoverable: Bool = false

    @Parameter(title: "App") var app: String
    @Parameter(title: "Command") var what: String

    init() {}
    init(app: String, what: String) {
        self.app = app
        self.what = what
    }

    func perform() async throws -> some IntentResult {
        guard let shared, let folder = WidgetPlace.folder(of: app, in: shared) else { return .result() }
        try? JSONEncoder().encode(WidgetOrder(what: what, at: Date().timeIntervalSince1970))
            .write(to: folder.appendingPathComponent(WidgetPlace.order), options: .atomic)
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(WidgetPlace.command as CFString), nil, nil, true)
        // the widget is drawn anew right after this: by then the app has done it and written that down
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        return .result()
    }
}

// MARK: when

struct AppEntry: TimelineEntry {
    var date: Date
    /// Nil while no app is chosen, or when it can't be shown any more.
    var app: WidgetApp?
    var face: WidgetFace
    var icon: UIImage?
    var cover: UIImage?
    var piece: UIImage?
}

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> AppEntry {
        AppEntry(date: Date(), face: WidgetFace(title: "Tandem", text: "An app of yours", symbol: "square.on.square"))
    }

    func snapshot(for configuration: ChooseAppIntent, in context: Context) async -> AppEntry {
        // the widget gallery has no choice yet: any app shows what it is like
        entry(configuration.app?.id ?? (context.isPreview ? allApps().first?.id : nil), configuration.content).entry
    }

    func timeline(for configuration: ChooseAppIntent, in context: Context) async -> Timeline<AppEntry> {
        await tellInstalled()
        let (entry, next) = self.entry(configuration.app?.id, configuration.content)
        return Timeline(entries: [entry], policy: .after(next))
    }

    private func entry(_ id: String?, _ content: ShownContent) -> (entry: AppEntry, next: Date) {
        let now = Date(), later = now.addingTimeInterval(1800)
        func plain(_ title: String, _ text: String) -> (entry: AppEntry, next: Date) {
            (AppEntry(date: now, face: WidgetFace(title: title, text: text, symbol: "square.on.square")), later)
        }
        guard let shared else { return plain("Tandem", "Widgets don’t work with this installation") }
        guard let id else { return plain("Choose an app", "Hold this widget and tap Edit Widget") }
        guard let folder = WidgetPlace.folder(of: id, in: shared),
              let app = WidgetPlace.read(WidgetApp.self, folder.appendingPathComponent(WidgetPlace.app)) else {
            return plain("Not available", "This app is locked, hidden or gone")
        }
        let feed = WidgetPlace.read(WidgetFeed.self, folder.appendingPathComponent(WidgetPlace.feed))
        let own = WidgetPlace.read(WidgetCard.self, folder.appendingPathComponent(WidgetPlace.card))
            ?? Bundle.main.url(forResource: app.bundleID, withExtension: "json").flatMap { WidgetPlace.read(WidgetCard.self, $0) }
        let piece = UIImage(contentsOfFile: folder.appendingPathComponent(WidgetPlace.piece).path)
        let face = WidgetRules.face(app, feed, card: own, content: WidgetContent(rawValue: content.rawValue) ?? .automatic, hasPiece: piece != nil, now: now)
        return (AppEntry(date: now, app: app, face: face,
                      icon: UIImage(contentsOfFile: folder.appendingPathComponent(WidgetPlace.icon).path),
                      cover: face.picture == .cover ? UIImage(contentsOfFile: folder.appendingPathComponent(WidgetPlace.cover).path) : nil,
                      piece: face.picture == .piece ? piece : nil),
                WidgetRules.nextLook(feed, now: now))
    }
}

// MARK: drawing

struct EntryView: View {
    let entry: AppEntry
    @Environment(\.widgetFamily) private var family

    private var size: WidgetFaceView.Size {
        switch family {
        case .systemSmall: .small
        case .systemLarge: .large
        case .accessoryRectangular: .line
        case .accessoryCircular: .round
        default: .medium
        }
    }

    var body: some View {
        WidgetFaceView(face: entry.face, size: size, icon: entry.icon, cover: entry.cover, piece: entry.piece, button: button)
            .widgetURL(entry.app.map(tap))
            .containerBackground(for: .widget) { WidgetBackdrop(face: entry.face, cover: entry.cover, piece: entry.piece) }
    }

    /// The small ones are one place to tap, so there it also stands for the first button.
    private func tap(_ app: WidgetApp) -> URL {
        if size != .medium, size != .large, entry.face.tap == .open, let first = entry.face.controls.first, !first.staysHere { return first.action.link(app) }
        return entry.face.tap.link(app)
    }

    private func button(_ item: WidgetFace.Button, _ label: AnyView) -> AnyView {
        guard let app = entry.app else { return label }
        if item.staysHere, case .tell(let what) = item.action {
            return AnyView(Button(intent: TellAppIntent(app: app.id, what: what)) { label }.buttonStyle(.plain))
        }
        return AnyView(Link(destination: item.action.link(app)) { label })
    }
}

// MARK: - all apps

/// Icons of the apps in Tandem. A new app is there by itself.
struct TandemAppsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetPlace.allKind, intent: ChooseAppsIntent.self, provider: AppsProvider()) { entry in
            AppsEntryView(entry: entry).containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Apps in Tandem")
        .description("Every app in Tandem, one tap away. New ones appear by themselves.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

struct ChooseAppsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose apps"
    static let description: IntentDescription = "Leave it empty for every app."

    @Parameter(title: "Only these apps") var apps: [TandemApp]?
}

struct AppsEntry: TimelineEntry {
    var date: Date
    var items: [AppGridView.Item]
}

struct AppsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> AppsEntry { AppsEntry(date: Date(), items: []) }
    func snapshot(for configuration: ChooseAppsIntent, in context: Context) async -> AppsEntry { entry(configuration, context.family) }
    func timeline(for configuration: ChooseAppsIntent, in context: Context) async -> Timeline<AppsEntry> {
        // Tandem draws it anew when an app comes or goes
        Timeline(entries: [entry(configuration, context.family)], policy: .after(Date().addingTimeInterval(6 * 3600)))
    }

    private func entry(_ configuration: ChooseAppsIntent, _ family: WidgetFamily) -> AppsEntry {
        guard let shared else { return AppsEntry(date: Date(), items: []) }
        let apps = WidgetRules.shown(allApps(), chosen: configuration.apps?.map(\.id) ?? [], places: AppsEntryView.rows(family) * AppGridView.columns)
        return AppsEntry(date: Date(), items: apps.map { app in
            let icon = WidgetPlace.folder(of: app.id, in: shared).flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(WidgetPlace.icon).path) }
            return AppGridView.Item(id: app.id, name: app.name, icon: icon, link: WidgetAction.open.link(app))
        })
    }
}

struct AppsEntryView: View {
    let entry: AppsEntry
    @Environment(\.widgetFamily) private var family

    static func rows(_ family: WidgetFamily) -> Int { family == .systemLarge ? 4 : 2 }

    var body: some View {
        if entry.items.isEmpty {
            Text("Apps you add to Tandem appear here").font(.footnote).foregroundStyle(.secondary)
        } else {
            AppGridView(items: entry.items, rows: Self.rows(family))
        }
    }
}
