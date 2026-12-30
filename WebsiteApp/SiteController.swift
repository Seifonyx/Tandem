//
//  SiteController.swift
//  The website, filling the screen, without anything of a browser around it.
//

import UIKit
import WebKit

/// Holds the page. A player that fills the screen takes the whole web view to a window of WebKit's own, and leaves something
/// in its place. Constraints on the web view don't survive that: turned on its side it was gone, and back it kept the old size.
private final class PageHolder: UIView {
    /// A finger was on the page since it was opened.
    private(set) var isUsed = false

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.type == .touches { isUsed = true }
        return super.hitTest(point, with: event)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.forEach { $0.frame = bounds }
    }
}

final class SiteController: UIViewController {
    private let start: URL
    private let name: String
    private lazy var web = makeWeb()
    private let holder = PageHolder()
    private let progress = UIProgressView(progressViewStyle: .bar)
    private let notice = Notice()
    private let trouble = Trouble()
    private var watching: [NSKeyValueObservation] = []
    private var timer: Timer?
    private var kept = ""
    /// Scrolls back to here once the page is long enough again.
    private var scrollTo: Double?
    private var scrollUntil = Date.distantPast
    private var timesThere = 0
    private var lastAsked: URL?
    /// A tapped link that stayed here is loading: where the site forwards it to is part of it.
    private var isFollowing = false
    private let eyes = Eyes()
    private let extensions = SiteExtensions()
    private let downloads = Downloads()
    private var sizeBar: TextSizeBar?
    /// The page is a file itself, such as a PDF or a picture.
    private var isFile = false
    private lazy var awake = Awake(web, in: holder)
    private var isAway = false
    private var lastTick = Date()
    private let color: UIColor?
    /// The website itself, also where its address forwards to.
    private var homes: [URL]
    private var isGoingHome = false
    private var home: String?
    /// Windows the page opened by itself, kept a moment so that it believes in them.
    private var windows: [QuietWindow] = []
    private var lastWindow = Date.distantPast
    /// A page is on its way. The frames inside one load all the time, that is nobody's business.
    private var isOnItsWay = false
    /// The page as it was, over the one that is loading again.
    private var cover: UIImageView?
    private var coveredSince = Date()
    private var pictureTaken = Date.distantPast
    private var isPictureOld = false
    private var icon: UIView?

    init(start: URL, name: String, color: UIColor? = nil) {
        self.start = start
        self.name = name
        self.color = color
        homes = [start]
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: the screen

    private func makeWeb() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        // an app's player starts when it is told to, also when that comes a moment after the tap or from the page around it
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // sites look for Safari's name before they send the page made for iPhones
        let system = ProcessInfo.processInfo.operatingSystemVersion
        configuration.applicationNameForUserAgent = "Version/\(system.majorVersion).\(system.minorVersion) Mobile/15E148 Safari/604.1"
        if #available(iOS 15.4, *) { configuration.preferences.isElementFullscreenEnabled = true }
        Taps.watch(configuration, start: start)
        eyes.watch(configuration)
        extensions.prepare(configuration)
        let web = WKWebView(frame: .zero, configuration: configuration)
        // only for someone who turned on Web Inspector in the iPhone's settings
        if #available(iOS 16.4, *) { web.isInspectable = true }
        if #available(iOS 16.0, *) { web.isFindInteractionEnabled = true }
        web.pageZoom = TextSize.now
        web.allowsBackForwardNavigationGestures = true
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        return web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let place = Place.load(start: start)
        paint(UIColor(parts: place?.color) ?? color ?? .systemBackground)

        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(web)
        for part in [holder, progress, trouble, notice] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            holder.topAnchor.constraint(equalTo: safe.topAnchor),
            holder.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            holder.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            progress.topAnchor.constraint(equalTo: safe.topAnchor),
            progress.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            trouble.topAnchor.constraint(equalTo: view.topAnchor),
            trouble.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trouble.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            trouble.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            notice.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            notice.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12),
            notice.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12),
        ])
        trouble.isHidden = true
        trouble.onRetry = { [weak self] in self?.tryAgain() }

        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self] _ in
            self?.web.reload()
            self?.offerOptions()
        }, for: .valueChanged)
        web.scrollView.refreshControl = refresh

        watching = [
            web.observe(\.estimatedProgress) { [weak self] _, _ in MainActor.assumeIsolated { self?.showProgress() } },
            web.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated {
                self?.showProgress()
                self?.extensions.pageChanged()
            } },
            web.observe(\.themeColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.followColor() } },
            web.observe(\.underPageBackgroundColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.followColor() } },
            web.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.pageChanged() } },
        ]
        if #available(iOS 16.0, *) {
            watching.append(web.observe(\.fullscreenState) { [weak self] web, _ in MainActor.assumeIsolated { self?.fullScreenChanged(web.fullscreenState.rawValue) } })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        awake.cover = { [weak self] in self?.coverUp() }
        awake.uncover = { [weak self] in self?.uncover($0) }
        Awake.listen()
        NotificationCenter.default.addObserver(self, selector: #selector(wentAway), name: Notification.Name(Awake.left), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(tandemCameBack), name: Notification.Name(Awake.back), object: nil)
        if place != nil { coverUp() }
        if cover == nil { showIcon() }
        extensions.present = { [weak self] in self?.showOver($0) }
        downloads.present = { [weak self] in self?.showOver($0) }
        downloads.say = { [weak self] in self?.notice.show($0, button: $1, stays: $2, isAboutPage: false, action: $3) }
        extensions.start(on: web) { [weak self] in self?.open(place) }
        #if targetEnvironment(simulator)
        // Apple's own swipe does nothing here when a test makes it, not even on a plain web view, so the tests get this one
        web.allowsBackForwardNavigationGestures = false
        let swipe = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(swiped))
        swipe.edges = .left
        swipe.delegate = self
        view.addGestureRecognizer(swipe)
        #endif
    }

    #if targetEnvironment(simulator)
    @objc private func swiped(_ swipe: UIScreenEdgePanGestureRecognizer) { if swipe.state == .ended { web.goBack() } }
    #endif

    override var preferredStatusBarStyle: UIStatusBarStyle { view.backgroundColor?.resolvedColor(with: traitCollection).isDark == true ? .lightContent : .darkContent }

    private func paint(_ color: UIColor) {
        guard color != view.backgroundColor else { return }
        UIView.animate(withDuration: view.window == nil ? 0 : 0.25, delay: 0, options: .allowUserInteraction) { self.view.backgroundColor = color }
        setNeedsStatusBarAppearanceUpdate()
    }

    private func followColor() {
        guard web.url != nil else { return }
        if let color = web.themeColor {
            paint(color)
        } else if !isOnItsWay {
            // before a page is there its background is white, whatever it is going to be
            paint(web.underPageBackgroundColor ?? .systemBackground)
        }
    }

    private func showProgress() {
        progress.isHidden = !isOnItsWay
        progress.setProgress(Float(web.estimatedProgress), animated: isOnItsWay)
    }

    private func arrived() {
        isOnItsWay = false
        showProgress()
        followColor()
        uncoverIfThere()
        icon?.removeFromSuperview()
        icon = nil
    }

    private func fullScreenChanged(_ state: Int) {
        // WebKit keeps the page clear of the home bar, and of 8 points more, in full screen too: a black line under the video.
        // It puts its own way back when full screen ends.
        if state == 2 { web.scrollView.contentInsetAdjustmentBehavior = .never }
        let size = view.window?.bounds.size ?? .zero
        Place.log("full screen: \(["no", "coming", "yes", "going"].indices.contains(state) ? ["no", "coming", "yes", "going"][state] : "\(state)"), \(Int(size.width))x\(Int(size.height))")
    }

    // MARK: leaving and coming back

    @objc func wentAway() {
        guard !isAway else { return }
        isAway = true
        keepPlace(isLeaving: true)
        awake.wentAway()
    }

    @objc private func tandemCameBack() { cameBack(isSure: true) }

    /// Not sure: it can also be that only a banner or the control centre went.
    func cameBack(isSure: Bool) {
        guard isAway || isSure else { return }
        isAway = false
        lastTick = Date()
        // a page on its way has its picture over it already
        if !isOnItsWay, cover == nil, trouble.isHidden, web.url != nil { awake.cameBack() }
    }

    private func tick() {
        // iOS paused the app and nobody said so
        if Date().timeIntervalSince(lastTick) > 8 { cameBack(isSure: true) }
        lastTick = Date()
        keepPlace()
        lookForChanges()
    }

    // MARK: the place

    private func open(_ place: Place?) {
        guard let place, let page = URL(string: place.page) else {
            Place.log("opened at the start")
            go(to: start)
            return
        }
        Place.log("opened again where it was, \(Int(place.scroll)) down, with its history: \(place.session != nil)")
        if let kept = place.home, let url = URL(string: kept) {
            home = kept
            homes.append(url)
        }
        startScrolling(to: place.scroll)
        lastAsked = page
        guard let session = place.session else {
            go(to: page)
            return
        }
        web.interactionState = session
        // a record this iOS can't read does nothing at all
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.web.url == nil, !self.web.isLoading, self.trouble.isHidden else { return }
            Place.log("its history could not be read")
            self.go(to: page)
        }
    }

    private func go(to url: URL) {
        lastAsked = url
        isGoingHome = url == start
        web.load(URLRequest(url: url))
    }

    /// Kept every 2 seconds while something changes, and when the app is left.
    func keepPlace(isLeaving: Bool = false) {
        defer {
            keepPicture(now: isLeaving)
            if isLeaving { Place.finishWriting() }
        }
        // not while it is still on its way back to where it was
        guard let page = web.url, page.scheme?.hasPrefix("http") == true, trouble.isHidden, scrollTo == nil else { return }
        let scroll = Double(max(0, web.scrollView.contentOffset.y))
        let now = "\(page.absoluteString) \(Int(scroll))"
        guard now != kept else { return }
        kept = now
        isPictureOld = true
        Place(start: start.absoluteString, page: page.absoluteString, scroll: scroll, session: web.interactionState as? Data,
              color: view.backgroundColor?.resolvedColor(with: traitCollection).parts, home: home).save()
    }

    // MARK: its last picture

    private func coverUp() {
        guard cover == nil, let picture = Place.picture() else { return }
        let cover = UIImageView(image: picture)
        cover.isUserInteractionEnabled = false
        cover.contentMode = .top
        cover.clipsToBounds = true
        cover.frame = holder.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.addSubview(cover)
        self.cover = cover
        coveredSince = Date()
        // never for long: what is under it is what counts
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak cover] in
            if let self, let cover, self.cover === cover { self.uncover("it took too long") }
        }
    }

    /// Nothing to show yet, the first time: its icon, under the page, which draws over it.
    private func showIcon() {
        guard let picture = UIImage(named: "AppIcon60x60") else { return }
        let icon = UIImageView(image: picture)
        icon.layer.cornerRadius = 16
        icon.layer.cornerCurve = .continuous
        icon.clipsToBounds = true
        icon.translatesAutoresizingMaskIntoConstraints = false
        let under = UIView(frame: holder.bounds)
        under.isUserInteractionEnabled = false
        under.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: under.centerXAnchor), icon.centerYAnchor.constraint(equalTo: under.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 72), icon.heightAnchor.constraint(equalToConstant: 72),
        ])
        holder.insertSubview(under, at: 0)
        self.icon = under
    }

    private func uncover(_ why: String) {
        guard let cover else { return }
        self.cover = nil
        Place.log("its last picture was shown for \(String(format: "%.1f", Date().timeIntervalSince(coveredSince))) s, \(why)")
        UIView.animate(withDuration: 0.25, delay: 0, options: .allowUserInteraction) { cover.alpha = 0 } completion: { _ in cover.removeFromSuperview() }
    }

    /// The page is there, and at its place.
    private func uncoverIfThere() {
        guard cover != nil, !isOnItsWay, web.url != nil, scrollTo == nil || timesThere > 0 else { return }
        // what a page draws right after it arrived comes a moment later
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.uncover("the page is there") }
    }

    /// At most every 10 seconds, and when the app is left.
    private func keepPicture(now: Bool = false) {
        // a player moves on without the page changing, so leaving always takes one
        guard isPictureOld || now && Date().timeIntervalSince(pictureTaken) > 1, cover == nil, !isOnItsWay, scrollTo == nil, trouble.isHidden, presentedViewController == nil,
              now || Date().timeIntervalSince(pictureTaken) > 10, web.bounds.width > 0, web.window === view.window else { return }
        // not under a finger: it could make the page stutter
        guard now || !(web.scrollView.isTracking || web.scrollView.isDecelerating) else { return }
        isPictureOld = false
        pictureTaken = Date()
        web.takeSnapshot(with: nil) { image, _ in
            if let image { Place.keep(image) }
        }
    }

    /// Something was turned on or off for this website in Tandem, or an extension was slower than the page.
    private func lookForChanges() {
        extensions.look(on: web, isBusy: presentedViewController != nil || isOnItsWay || cover != nil, isUsed: holder.isUsed) { [weak self] in
            guard let self, self.web.url != nil else { return }
            self.startScrolling(to: self.scrollTo ?? Double(max(0, self.web.scrollView.contentOffset.y)))
            self.web.reload()
        }
    }

    private func startScrolling(to scroll: Double) {
        guard scroll > 1 else { return }
        scrollTo = scroll
        timesThere = 0
        scrollUntil = Date().addingTimeInterval(15)
    }

    /// Pages fill up bit by bit, so this waits until there is something to scroll to. A finger on the page ends it.
    private func scrollBack() {
        guard let target = scrollTo else { return }
        let view = web.scrollView
        if view.isTracking || view.isDecelerating || Date() > scrollUntil {
            scrollTo = nil
            return
        }
        // there, and still there a second later: a page that is still being drawn can jump back up
        timesThere = abs(view.contentOffset.y - target) < 2 ? timesThere + 1 : 0
        uncoverIfThere()
        if timesThere > 4 {
            scrollTo = nil
            return
        }
        if timesThere == 0, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom >= target - 1 {
            view.setContentOffset(CGPoint(x: view.contentOffset.x, y: target), animated: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.scrollBack() }
    }

    private func isHome(_ url: URL) -> Bool { homes.contains { SiteRules.isSameSite($0, url) } }

    private func way(to url: URL, isTapped: Bool, isNewWindow: Bool) -> SiteRules.Way {
        isHome(url) ? .here : SiteRules.way(to: url, from: web.url, start: start, isTapped: isTapped, isNewWindow: isNewWindow)
    }

    private func refused(_ url: URL, _ what: String) {
        Place.log("\(what) to \(url.host ?? url.scheme ?? "?") by the page itself, not opened")
    }

    private func pageChanged() {
        extensions.pageChanged()
        guard let url = web.url, url.host != nil else { return }
        if isHome(url) {
            notice.endStaying()
        } else {
            notice.show("This is \(SiteRules.site(of: url.host ?? ""))", button: "Back to \(name)", stays: true) { [weak self] in
                guard let self else { return }
                // the last page of the website itself, or its start
                if let last = self.web.backForwardList.backList.last(where: { self.isHome($0.url) }) {
                    self.web.go(to: last)
                } else {
                    self.go(to: self.start)
                }
            }
        }
    }

    // MARK: options

    /// There are no buttons on a website, so these come with pulling the page down.
    private func offerOptions() {
        // on another website the way back is there, and a download that is running stays in sight
        guard web.url.map(isHome) == true, !notice.isStaying else { return }
        notice.show(!extensions.buttons.isEmpty ? "Extensions and more" : extensions.isBlocking ? "Ad blocker is on" : name, button: "Options", stays: false) { [weak self] in self?.showOptions() }
    }

    private func showOptions() {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        if #available(iOS 16.0, *) {
            sheet.addAction(UIAlertAction(title: "Find on this page", style: .default) { [weak self] _ in self?.web.findInteraction?.presentFindNavigator(showingReplace: false) })
        }
        sheet.addAction(UIAlertAction(title: "Text size", style: .default) { [weak self] _ in self?.showSizes() })
        if isFile, let url = web.url {
            sheet.addAction(UIAlertAction(title: "Save this file", style: .default) { [weak self] _ in
                guard let self else { return }
                Task { self.downloads.take(await self.web.startDownload(using: URLRequest(url: url))) }
            })
        }
        for file in downloads.ready.suffix(3) {
            sheet.addAction(UIAlertAction(title: "Save \(file.lastPathComponent)", style: .default) { [weak self] _ in self?.downloads.save(file) })
        }
        for button in extensions.buttons {
            sheet.addAction(UIAlertAction(title: button.name, style: .default) { _ in button.open() })
        }
        if extensions.isBlocking {
            sheet.addAction(UIAlertAction(title: "Load without the ad blocker", style: .default) { [weak self] _ in
                guard let self else { return }
                self.extensions.letAdsIn(on: self.web)
                self.web.reload()
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        showOver(sheet)
    }

    private func showSizes() {
        guard sizeBar?.superview == nil else { return }
        let bar = TextSizeBar { [weak self] in self?.web.pageZoom = $0 }
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
        sizeBar = bar
    }

    private func showOver(_ screen: UIViewController) {
        // on an iPad these point at something
        screen.popoverPresentationController?.sourceView = view
        screen.popoverPresentationController?.sourceRect = notice.frame
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(screen, animated: true)
    }

    // MARK: trouble

    private func failed(_ error: Error) {
        let error = error as NSError
        web.scrollView.refreshControl?.endRefreshing()
        isFollowing = false
        arrived()
        // stopped for another page, or a link that was sent to Safari
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" { return }
        Place.log("could not load: \(error.domain) \(error.code)")
        let isOffline = [NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorNetworkConnectionLost].contains(error.code)
        uncover("there is trouble")
        trouble.show(isOffline ? "No internet connection" : "\(name) can’t be reached", about: isOffline ? "" : error.localizedDescription)
    }

    private func tryAgain() {
        trouble.isHidden = true
        go(to: lastAsked ?? start)
    }

    fileprivate func leave(to url: URL) {
        UIApplication.shared.open(url)
    }
}

#if targetEnvironment(simulator)
extension SiteController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ one: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif

// MARK: - Pages

extension SiteController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.allow) }
        // the page says itself that it is a file to keep, also one it made (blob:)
        if action.shouldPerformDownload { return decisionHandler(.download) }
        // a new window is decided in createWebViewWith, and what a page has inside it is its own business
        guard let frame = action.targetFrame else { return decisionHandler(.allow) }
        let scheme = url.scheme?.lowercased() ?? ""
        guard frame.isMainFrame || !["http", "https", "about", "blob", "data"].contains(scheme) else { return decisionHandler(.allow) }
        let isLink = action.navigationType == .linkActivated && eyes.sawTap(on: url)
        // an advertisement that got no window takes the page instead
        if frame.isMainFrame, !isLink, !isFollowing, action.navigationType == .other || action.navigationType == .linkActivated,
           Date().timeIntervalSince(lastWindow) < 3, scheme.hasPrefix("http"), !isHome(url), !SiteRules.isSameSite(url, webView.url), !SiteRules.isSignIn(url) {
            decisionHandler(.cancel)
            refused(url, "a page")
            return
        }
        switch way(to: url, isTapped: isLink && !isFollowing, isNewWindow: false) {
        case .here:
            if frame.isMainFrame {
                isFollowing = isLink
                if scheme.hasPrefix("http") { lastAsked = url }
            }
            decisionHandler(.allow)
        case .outside:
            decisionHandler(.cancel)
            leave(to: url)
        case .never:
            decisionHandler(.cancel)
            refused(url, "a link")
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        let isAttached = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        // what a frame can't show is nobody's business, unless it was sent as a file: many sites download that way
        guard isAttached || (response.isForMainFrame && !response.canShowMIMEType) else {
            if response.isForMainFrame { isFile = SiteRules.isFile(response.response.mimeType) }
            return decisionHandler(.allow)
        }
        decisionHandler(.download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { began(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { began(download) }

    private func began(_ download: WKDownload) {
        // no page comes of it
        isFollowing = false
        arrived()
        downloads.take(download)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isOnItsWay = true
        showProgress()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isFollowing = false
        trouble.isHidden = true
        if isGoingHome, let url = webView.url, url.host != nil {
            isGoingHome = false
            if !isHome(url) { homes.append(url) }
            home = url.absoluteString
            pageChanged()
        }
        followColor()
        scrollBack()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        webView.scrollView.refreshControl?.endRefreshing()
        arrived()
        keepPlace()
        extensions.arrived()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    /// iOS took the page's memory back. It is loaded again, at the same place.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Place.log("iOS closed the page, loading it again")
        startScrolling(to: Double(webView.scrollView.contentOffset.y))
        webView.reload()
    }
}

// MARK: - Windows and questions

extension SiteController: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let url = action.request.url
        if let url, action.navigationType == .linkActivated, eyes.sawTap(on: url), !SiteRules.isSignIn(url) {
            if way(to: url, isTapped: true, isNewWindow: true) == .here { webView.load(action.request) } else { leave(to: url) }
            return nil
        }
        // a page of its own in a new window: there is only one here
        if let url, url.host != nil, isHome(url), url != webView.url {
            webView.load(action.request)
            return nil
        }
        lastWindow = Date()
        eyes.giveBackTap(in: action.sourceFrame, of: webView)
        let window = QuietWindow(configuration) { [weak self] url, window in self?.decide(url, window) ?? .closed }
        windows = windows.suffix(2) + [window]
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self, weak window] in
            self?.windows.removeAll { $0 === window }
        }
        return window.web
    }

    private func decide(_ url: URL, _ window: QuietWindow) -> QuietWindow.Fate {
        if SiteRules.isSignIn(url), presentedViewController == nil {
            // its screen keeps it from here on
            windows.removeAll { $0 === window }
            present(UINavigationController(rootViewController: SignInWindow(window)), animated: true)
            return .shown
        }
        if url.host != nil, isHome(url), url != web.url {
            web.load(URLRequest(url: url))
        } else {
            refused(url, "a window")
        }
        return .closed
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor () -> Void) {
        question(message, orElse: { completionHandler() }) { alert in
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (Bool) -> Void) {
        question(message, orElse: { completionHandler(false) }) { alert in
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor (String?) -> Void) {
        question(prompt, orElse: { completionHandler(nil) }) { alert in
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in completionHandler(alert?.textFields?.first?.text ?? "") })
        }
    }

    /// WebKit ends the app when a question is never answered, so one that can't be shown is answered at once.
    private func question(_ message: String, orElse: () -> Void, _ fill: (UIAlertController) -> Void) {
        guard presentedViewController == nil, view.window != nil else { return orElse() }
        let alert = UIAlertController(title: name, message: message, preferredStyle: .alert)
        fill(alert)
        present(alert, animated: true)
    }
}
