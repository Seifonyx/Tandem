//
//  Extensions.swift
//  What the person added for this website in Tandem: the ad blocker, and browser extensions. Tandem leaves them in this
//  app's own folder (LiveContainerSwiftUI/Websites/WebExtensions.swift).
//

import UIKit
import WebKit

@MainActor
final class SiteExtensions {
    private let folder: URL
    private var chosen: ExtensionRules.Chosen
    private var isChanging = false
    /// They came after the page: it has to be loaded once more to have them.
    private var isLate = false
    private var host: AnyObject?
    private(set) var isBlocking = false
    /// Shows a page of an extension over the website.
    var present: (UIViewController) -> Void = { _ in }

    init() {
        // the tests bring their own
        folder = ProcessInfo.processInfo.environment["TDWebsiteExtensions"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Bundle.main.bundleURL.appendingPathComponent(ExtensionRules.place, isDirectory: true)
        chosen = ExtensionRules.Chosen(ads: nil, items: [])
        chosen = given() ?? chosen
    }

    private func given() -> ExtensionRules.Chosen? {
        (try? Data(contentsOf: folder.appendingPathComponent(ExtensionRules.chosen))).flatMap { try? JSONDecoder().decode(ExtensionRules.Chosen.self, from: $0) }
    }

    /// Before the web view is made.
    func prepare(_ configuration: WKWebViewConfiguration) {
        // also with none: one can be turned on while the website is open
        guard #available(iOS 18.4, *) else { return }
        // only now: once WebKit runs, one of these can be the one it is writing
        Self.clearCutOff()
        let host = ExtensionHost { [weak self] in self?.present($0) }
        configuration.webExtensionController = host.controller
        self.host = host
    }

    private static func clearCutOff() {
        let fm = FileManager.default, place = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(SiteRules.ruleLists, isDirectory: true)
        var count = 0, bytes = 0
        for folder in (try? fm.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? [] {
            for file in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? [] where SiteRules.isCutOff(file.lastPathComponent) {
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                guard (try? fm.removeItem(at: file)) != nil else { continue }
                count += 1
                bytes += size
            }
        }
        if count > 0 { Place.log("extensions: \(count) half written files of WebKit's taken away, \(bytes / 1024 / 1024) MB") }
    }

    /// The page comes once everything is ready, after 3 seconds at most. The very first start of an extension can take longer,
    /// and a page that spoke to it before that gets no answer: look loads that page again.
    func start(on web: WKWebView, then go: @escaping () -> Void) {
        var isGone = false
        let leave = {
            guard !isGone else { return }
            isGone = true
            go()
        }
        guard chosen.ads != nil || !chosen.items.isEmpty else { return leave() }
        let began = Date()
        let longest: TimeInterval = 3
        DispatchQueue.main.asyncAfter(deadline: .now() + longest) { leave() }
        Task { @MainActor in
            async let ads: Void = blockAds(on: web)
            async let extensions: Void = load(on: web)
            _ = await (ads, extensions)
            let took = Date().timeIntervalSince(began)
            isLate = took > longest
            Place.log("extensions: ready after \(String(format: "%.1f", took)) s" + (isLate ? ", the page didn't wait for them" : ""))
            leave()
        }
    }

    /// Looks whether something was turned on or off in Tandem while the website was open, or came after the page, and loads the
    /// page again with it. Not while something plays: it would stop. What was only late never disturbs a page in use.
    func look(on web: WKWebView, isBusy: Bool, isUsed: Bool, reload: @escaping () -> Void) {
        guard !isChanging, !isBusy else { return }
        if isLate, isUsed {
            isLate = false
            Place.log("extensions: too late for this page, and it is in use: from the next one on")
        }
        let now = given() ?? chosen
        let isNew = now != chosen
        guard isNew || isLate else { return }
        isChanging = true
        web.requestMediaPlaybackState { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard state != .playing else {
                    self.isChanging = false
                    return
                }
                self.isLate = false
                guard isNew else {
                    self.isChanging = false
                    Place.log("extensions: the page is loaded again with them")
                    return reload()
                }
                self.chosen = now
                Task { @MainActor in
                    web.configuration.userContentController.removeAllContentRuleLists()
                    self.isBlocking = false
                    if #available(iOS 18.4, *), let host = self.host as? ExtensionHost { host.unload() }
                    async let ads: Void = self.blockAds(on: web)
                    async let extensions: Void = self.load(on: web)
                    _ = await (ads, extensions)
                    Place.log("extensions: changed while it was open")
                    self.isChanging = false
                    reload()
                }
            }
        }
    }

    // MARK: advertisements

    private func blockAds(on web: WKWebView) async {
        guard let version = chosen.ads else { return }
        let began = Date()
        let rules = folder.appendingPathComponent(ExtensionRules.adRules, isDirectory: true)
        try? FileManager.default.createDirectory(at: rules, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: rules) else { return Place.log("ad blocker: no place for its list") }
        var list: WKContentRuleList? = await withCheckedContinuation { done in
            store.lookUpContentRuleList(forIdentifier: ExtensionRules.adName) { list, _ in done.resume(returning: list) }
        }
        var how = "ready made"
        if list == nil {
            // iOS was updated since Tandem made it. It takes a few seconds, once.
            how = "made here"
            let file = folder.appendingPathComponent(ExtensionRules.ads)
            let found = await Task.detached { (try? Data(contentsOf: file)).flatMap(ExtensionRules.grouped).map { String(decoding: $0, as: UTF8.self) } }.value
            guard let text = found else {
                return Place.log("ad blocker: its list is missing")
            }
            let made: (WKContentRuleList?, String) = await withCheckedContinuation { done in
                store.compileContentRuleList(forIdentifier: ExtensionRules.adName, encodedContentRuleList: text) { list, error in
                    done.resume(returning: (list, error.map { "\($0)" } ?? ""))
                }
            }
            list = made.0
            if list == nil { return Place.log("ad blocker: iOS refused the list: \(made.1.prefix(200))") }
        }
        guard let list else { return }
        web.configuration.userContentController.add(list)
        isBlocking = true
        var own: WKContentRuleList? = await withCheckedContinuation { done in
            store.lookUpContentRuleList(forIdentifier: ExtensionRules.tapAdName) { list, _ in done.resume(returning: list) }
        }
        if own == nil {
            own = await withCheckedContinuation { done in
                store.compileContentRuleList(forIdentifier: ExtensionRules.tapAdName, encodedContentRuleList: ExtensionRules.tapAds) { list, _ in done.resume(returning: list) }
            }
        }
        if let own { web.configuration.userContentController.add(own) } else { Place.log("ad blocker: iOS refused the rule for ads that take taps") }
        Place.log("ad blocker: on, list \(version), \(how), \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
    }

    /// Until the website is opened anew: some don't work with it.
    func letAdsIn(on web: WKWebView) {
        web.configuration.userContentController.removeAllContentRuleLists()
        isBlocking = false
        Place.log("ad blocker: off until this is opened again")
    }

    // MARK: extensions

    private func load(on web: WKWebView) async {
        guard #available(iOS 18.4, *), let host = host as? ExtensionHost else { return }
        await host.load(chosen.items, from: folder, on: web)
    }

    func arrived() {
        guard #available(iOS 18.4, *), let host = host as? ExtensionHost else { return }
        host.arrived()
    }

    /// The extensions that have something to show: a name, and what opens it.
    var buttons: [(name: String, open: () -> Void)] {
        guard #available(iOS 18.4, *), let host = host as? ExtensionHost else { return [] }
        return host.buttons
    }

    func pageChanged() {
        guard #available(iOS 18.4, *), let host = host as? ExtensionHost else { return }
        host.pageChanged()
    }
}

/// Opens once everything it waits for came, or when it is told to.
@MainActor
private final class Gate {
    private var missing: Int
    private var isOpen = false
    private var waiting: CheckedContinuation<Void, Never>?

    init(_ count: Int) { missing = count }

    func came() {
        missing -= 1
        if missing <= 0 { open() }
    }

    func open() {
        isOpen = true
        waiting?.resume()
        waiting = nil
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting = $0 }
    }
}

/// For an extension this website is a browser with one window and one tab.
@available(iOS 18.4, *)
@MainActor
final class ExtensionHost: NSObject, WKWebExtensionControllerDelegate, WKWebExtensionWindow, WKWebExtensionTab {
    let controller = WKWebExtensionController()
    private weak var web: WKWebView?
    private let present: (UIViewController) -> Void
    private var loaded: [WKWebExtensionContext] = []
    private var isTold = false
    private var isOpen = false

    init(present: @escaping (UIViewController) -> Void) {
        self.present = present
        super.init()
        controller.delegate = self
    }

    func load(_ items: [ExtensionRules.Chosen.Item], from folder: URL, on web: WKWebView) async {
        self.web = web
        for item in items {
            do {
                let place = folder.appendingPathComponent(ExtensionRules.folder(item.id), isDirectory: true)
                let manifest = place.appendingPathComponent("manifest.json")
                if let changed = (try? Data(contentsOf: manifest)).flatMap(ExtensionRules.adapted) { try changed.write(to: manifest) }
                let found = try await WKWebExtension(resourceBaseURL: place)
                let context = WKWebExtensionContext(for: found)
                // the same each time, so that it finds its settings again
                context.uniqueIdentifier = ExtensionRules.folder(item.id)
                context.isInspectable = true
                // adding it was the yes to what it asks for
                for permission in found.requestedPermissions { context.setPermissionStatus(.grantedExplicitly, for: permission) }
                for pattern in found.allRequestedMatchPatterns { context.setPermissionStatus(.grantedExplicitly, for: pattern) }
                try controller.load(context)
                loaded.append(context)
                Place.log("extension \(item.name) \(item.version): on" + (context.errors.isEmpty ? "" : ", but \(context.errors.map(\.localizedDescription).joined(separator: "; ").prefix(300))"))
            } catch {
                Place.log("extension \(item.name) \(item.version): not started: \(error.localizedDescription)")
            }
        }
        if !isOpen {
            isOpen = true
            controller.didOpenWindow(self)
            controller.didOpenTab(self)
            controller.didActivateTab(self, previousActiveTab: nil)
            controller.didFocusWindow(self)
        }
        // ready before the page is: a page that spoke to it earlier goes without an answer. All at once. How long the page
        // waits is up to start; this only ends it for one that never says anything
        guard !loaded.isEmpty else { return }
        let gate = Gate(loaded.count)
        for context in loaded { context.loadBackgroundContent { _ in MainActor.assumeIsolated { gate.came() } } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { MainActor.assumeIsolated { gate.open() } }
        await gate.wait()
    }

    func unload() {
        for context in loaded { try? controller.unload(context) }
        loaded = []
        isTold = false
    }

    /// For the log, once for each start: whether they reach the page, and what iOS had against them.
    func arrived() {
        guard !isTold, let page = web?.url, !loaded.isEmpty else { return }
        isTold = true
        for context in loaded {
            let name = context.webExtension.displayName ?? "?"
            Place.log("extension \(name): may read this page \(context.hasAccess(to: page)), has something for it \(context.hasInjectedContent(for: page)), missing here: \((context.unsupportedAPIs ?? []).sorted().joined(separator: " "))")
            context.loadBackgroundContent { error in
                let errors = [error].compactMap { $0 } + context.errors
                Place.log("extension \(name): background \(errors.isEmpty ? "runs" : errors.map(\.localizedDescription).joined(separator: "; ").prefix(500).description)")
            }
        }
    }

    func pageChanged() { controller.didChangeTabProperties([.URL, .title, .loading], for: self) }

    var buttons: [(name: String, open: () -> Void)] {
        loaded.compactMap { context in
            let hasPopup = context.action(for: self)?.presentsPopup == true
            guard hasPopup || context.optionsPageURL != nil else { return nil }
            return (context.webExtension.displayName ?? "Extension", { [weak self] in
                guard let self else { return }
                if hasPopup {
                    context.userGesturePerformed(in: self)
                    context.performAction(for: self)
                } else if let page = context.optionsPageURL {
                    self.show(page, of: context)
                }
            })
        }
    }

    private func show(_ page: URL, of context: WKWebExtensionContext) {
        guard let configuration = context.webViewConfiguration else { return }
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.load(URLRequest(url: page))
        let screen = UIViewController()
        screen.view = web
        screen.title = context.webExtension.displayName
        screen.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak screen] _ in screen?.dismiss(animated: true) })
        present(UINavigationController(rootViewController: screen))
    }

    // MARK: what it asks of a browser

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [self] }
    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { self }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action, for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let screen = action.popupViewController { present(screen) }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let page = extensionContext.optionsPageURL { show(page, of: extensionContext) }
        completionHandler(nil)
    }

    /// Only a page of its own, and only from its popup: many open a welcome page by themselves the first time.
    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        if let page = configuration.url, page.scheme == extensionContext.baseURL.scheme, extensionContext.action(for: self)?.popupWebView?.window != nil {
            show(page, of: extensionContext)
        }
        completionHandler(nil, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        completionHandler(permissions, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        completionHandler(matchPatterns, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>, in tab: (any WKWebExtensionTab)?,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        completionHandler(urls, nil)
    }

    // MARK: the window

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { [self] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { self }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }

    // MARK: the tab

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { self }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { 0 }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { web }
    func isSelected(for context: WKWebExtensionContext) -> Bool { true }
    func url(for context: WKWebExtensionContext) -> URL? { web?.url }
    func title(for context: WKWebExtensionContext) -> String? { web?.title }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { web?.isLoading != true }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        web?.reload()
        completionHandler(nil)
    }
}
