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
    private let chosen: ExtensionRules.Chosen
    private var host: AnyObject?
    private(set) var isBlocking = false
    /// Shows a page of an extension over the website.
    var present: (UIViewController) -> Void = { _ in }

    init() {
        // the tests bring their own
        folder = ProcessInfo.processInfo.environment["TDWebsiteExtensions"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Bundle.main.bundleURL.appendingPathComponent(ExtensionRules.place, isDirectory: true)
        chosen = (try? Data(contentsOf: folder.appendingPathComponent(ExtensionRules.chosen)))
            .flatMap { try? JSONDecoder().decode(ExtensionRules.Chosen.self, from: $0) } ?? ExtensionRules.Chosen(ads: nil, items: [])
    }

    /// Before the web view is made.
    func prepare(_ configuration: WKWebViewConfiguration) {
        guard #available(iOS 18.4, *), !chosen.items.isEmpty else { return }
        let host = ExtensionHost { [weak self] in self?.present($0) }
        configuration.webExtensionController = host.controller
        self.host = host
    }

    /// Everything that is ready within 3 seconds is there from the first page on, the rest joins when it is.
    func start(on web: WKWebView, then go: @escaping () -> Void) {
        var isGone = false
        let leave = {
            guard !isGone else { return }
            isGone = true
            go()
        }
        guard chosen.ads != nil || host != nil else { return leave() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { leave() }
        Task { @MainActor in
            async let ads: Void = blockAds(on: web)
            async let extensions: Void = load(on: web)
            _ = await (ads, extensions)
            leave()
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

/// For an extension this website is a browser with one window and one tab.
@available(iOS 18.4, *)
@MainActor
final class ExtensionHost: NSObject, WKWebExtensionControllerDelegate, WKWebExtensionWindow, WKWebExtensionTab {
    let controller = WKWebExtensionController()
    private weak var web: WKWebView?
    private let present: (UIViewController) -> Void
    private var loaded: [WKWebExtensionContext] = []
    private var isTold = false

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
        controller.didOpenWindow(self)
        controller.didOpenTab(self)
        controller.didActivateTab(self, previousActiveTab: nil)
        controller.didFocusWindow(self)
        // ready before the page is: a page that spoke to it earlier could go without an answer
        for context in loaded {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in context.loadBackgroundContent { _ in done.resume() } }
        }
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
