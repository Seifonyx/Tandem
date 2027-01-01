//
//  StageManager.swift
//  Tandem
//
//  Full screen multitasking: one app fills the screen, the others stay open behind it. A small handle on the edge of
//  the screen switches: pull it to slide to the app used before, tap it (or pull and hold) for every open app.
//
//  The apps' own views are what moves, not pictures of them, so an app is live from the first moment it shows. Only
//  their transforms change: an app is never resized, told it went to the background or sent a touch by a switch.
//

import AVFoundation
import UIKit

@available(iOS 16.0, *)
@MainActor @objc public class StageManager: NSObject {
    @objc public static let shared = StageManager()

    @objc public nonisolated static var isEnabled: Bool {
        LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode") == MultitaskMode.fullScreen.rawValue
    }

    /// What Tandem uses until the person chooses otherwise in Settings.
    static func registerDefaults() {
        LCUtils.appGroupUserDefault.register(defaults: ["LCMultitaskMode": MultitaskMode.fullScreen.rawValue])
        // without its extension an app can only run in place of Tandem
        if LCUtils.liveProcessBundleIdentifier() != nil {
            UserDefaults.standard.register(defaults: ["LCLaunchInMultitaskMode": true])
        }
    }

    private struct App {
        let uuid: String
        let bundle: String
        let name: String
        let info: LCAppInfo?
        /// Nil while the app is closed and only its card is left.
        var controller: DecoratedAppSceneViewController?
        var sleeper: StageSleeper?
        var opened = Date()
        /// When its process ended. Nil for one that was open when Tandem itself ended.
        var ended: Date?
        /// Tandem opened it again by itself.
        var isReopened = false
        /// Since when another app or Tandem itself is on screen.
        var hidden: Date?
        var view: UIView { controller?.view ?? sleeper! }
        var isAsleep: Bool { controller == nil }
    }

    /// Set by StageServices, or by the stand-ins of ci/harness.
    var reopening: StageReopening?
    var smallWindow: StageSmallWindow?

    private enum Phase {
        case resting, pulling, settling, switcher
    }

    private var apps: [String: App] = [:]
    private var order = StageOrder()
    private var phase = Phase.resting
    private var animator: UIViewPropertyAnimator?

    private var pullTarget: StagePlace?
    private var pullDistance: CGFloat = 0
    private var holdTimer: Timer?
    private var holdDistance: CGFloat = 0

    private var cards = StageCards(size: .zero, count: 0)
    private var cardOrder: [String] = []
    private var scroll: CGFloat = 0
    private var scrollStart: CGFloat = 0
    private var liftedCard: String?
    private var labels: [String: StageCardLabel] = [:]

    private let handle = StageHandle()
    private let dim = UIView()
    private let backdrop = UIVisualEffectView(effect: nil)
    private let overlay = StageOverlay()
    private var laidOutSize = CGSize.zero
    private var soundCheck: DispatchWorkItem?
    private let statusBar = StageStatusBar()
    private var statusBarTimer: Timer?
    private var loggedStatusBar = ""
    private var loggedHandle = ""
    private var handleTimer: Timer?

    private let tick = UIImpactFeedbackGenerator(style: .light)
    private let thump = UIImpactFeedbackGenerator(style: .medium)
    private let refresh = StageRefresh()

    private var opening: Set<String> = []
    /// Over an app that is starting, until it has drawn itself.
    private var covers: [String: StageSleeper] = [:]
    /// Over an app that rests (StageRest), and what it had worked by then.
    private var resting: [String: (card: StageSleeper, since: Date, work: Double?)] = [:]
    private var isAskingForSound = false
    private var isAway = false
    private var returned: Date?
    private var wentAway: Date?
    /// Opened again at the start and not yet proven to stay open: not on screen again if Tandem ends before it is.
    private var unproven: String?
    /// Goes into the small window as soon as it fills the screen.
    private var toFloat: String?

    private var host: UIView { MultitaskDockManager.shared.windowHostingView }

    // MARK: - Apps coming and going

    @objc public func add(_ controller: DecoratedAppSceneViewController, name: String, uuid: String) {
        attachIfNeeded()
        // what it left behind last time isn't about this start
        controller.appSceneVC?.startedAnew()
        let info = AppInfoProvider.shared.findAppInfo(appName: name, dataUUID: uuid)
        var app = App(uuid: uuid, bundle: controller.appSceneVC?.bundleId ?? "", name: info?.displayName() ?? name, info: info, controller: controller)
        if opening.remove(uuid) != nil, let sleeper = apps[uuid]?.sleeper {
            app.isReopened = true
            apps[uuid] = app
            wakeUp(app, from: sleeper)
            return
        }
        finishAnimations()
        if phase == .switcher { leaveSwitcher() }
        apps[uuid]?.sleeper?.removeFromSuperview()
        apps[uuid] = app
        order.open(uuid)
        log("opened \(app.name), \(apps.count) open")
        // it fills the screen from the start, whatever size it was made at
        app.view.bounds = CGRect(origin: .zero, size: host.bounds.size)
        app.view.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        cover(app, with: makeSleeper(uuid: uuid, name: app.name, info: info))
        appear(app)
    }

    /// Shows an app that is already open. False when it isn't open in this mode.
    func show(uuid: String) -> Bool {
        // one that is asleep is opened like any other, and takes its card's place
        guard let app = apps[uuid], let controller = app.controller else { return false }
        wake(uuid)
        if let url = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
            UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
            controller.appSceneVC.openURLScheme(url)
        }
        if order.floating == uuid {
            smallWindow?.stop(true)
            return true
        }
        finishAnimations()
        if phase == .switcher { leaveSwitcher() }
        guard order.current != uuid else { return true }
        order.open(uuid)
        log("back to \(app.name)")
        appear(app)
        return true
    }

    /// The app's process ended: closed here, by itself, or by iOS.
    @objc public func appExited(uuid: String, view: UIView) {
        guard let app = apps[uuid], app.view === view else {
            // closed from the switcher: already gone from the screen
            NotificationCenter.default.post(name: Notification.Name("TDAppEnded"), object: nil)
            view.removeFromSuperview()
            return
        }
        NotificationCenter.default.post(name: Notification.Name("TDAppEnded"), object: nil)
        covers[uuid] = nil
        resting.removeValue(forKey: uuid)?.card.removeFromSuperview()
        let wasOnScreen = order.current == uuid
        let end = howItEnded(app, onScreen: wasOnScreen)
        if order.floating == uuid {
            smallWindow?.stop(false)
        } else if end == .asleep {
            fallAsleep(app)
            return
        }
        finishAnimations()
        apps[uuid] = nil
        order.close(uuid)
        if phase == .switcher {
            view.removeFromSuperview()
            removeCard(uuid)
            return
        }
        endPull()
        guard wasOnScreen else {
            view.removeFromSuperview()
            settle()
            return
        }
        animate(duration: 0.3) {
            view.alpha = 0
            view.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        } completion: {
            view.removeFromSuperview()
        }
    }

    private func appear(_ app: App) {
        let view = app.view
        host.bringSubviewToFront(view)
        view.isHidden = false
        view.alpha = 0
        view.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        round(view)
        animate(duration: 0.32) {
            view.alpha = 1
            view.transform = .identity
        }
    }

    // MARK: - Views

    private func attachIfNeeded() {
        guard let window = host.window ?? MultitaskDockManager.shared.keyWindow, handle.superview == nil else { return }
        if let root = window.rootViewController { statusBar.attach(to: root) }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(left), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(cameBack), name: UIApplication.willEnterForegroundNotification, object: nil)

        backdrop.isHidden = true
        backdrop.frame = host.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.insertSubview(backdrop, at: 0)

        dim.backgroundColor = .black
        dim.alpha = 0
        dim.isHidden = true
        dim.isUserInteractionEnabled = false
        dim.frame = host.bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(dim)

        overlay.isHidden = true
        overlay.frame = window.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.home.addAction(UIAction { [weak self] _ in self?.leaveSwitcher(to: .home) }, for: .touchUpInside)
        overlay.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(overlayTapped(_:))))
        overlay.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(overlayPanned(_:))))
        overlay.onLayout = { [weak self] size in self?.sizeChanged(to: size) }
        window.addSubview(overlay)
        // its first layout is no change: it would cut the first app's movement short
        laidOutSize = window.bounds.size

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePulled(_:)))
        pan.maximumNumberOfTouches = 1
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleMoved(_:)))
        press.minimumPressDuration = 0.45
        press.allowableMovement = 6
        handle.addGestureRecognizer(pan)
        handle.addGestureRecognizer(press)
        handle.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTapped)))
        handle.onActivate = { [weak self] in self?.handleTapped() }
        window.addSubview(handle)
        placeHandle(savedHandlePosition, in: window.bounds.size)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
            self?.keepHandle()
            self?.letRest()
        } }
        timer.tolerance = 0.3
        RunLoop.main.add(timer, forMode: .common)
        handleTimer = timer
    }

    private func sizeChanged(to size: CGSize) {
        guard size != laidOutSize else { return }
        laidOutSize = size
        placeHandle(savedHandlePosition, in: size)
        guard phase != .resting else { return }
        finishAnimations()
        endPull()
        settle()
    }

    private func round(_ view: UIView) {
        view.layer.cornerCurve = .continuous
        view.layer.cornerRadius = screenCornerRadius
    }

    private lazy var screenCornerRadius: CGFloat = {
        let key = "_displayCornerRadius"
        guard UIScreen.main.responds(to: NSSelectorFromString(key)) else { return 0 }
        return UIScreen.main.value(forKey: key) as? CGFloat ?? 0
    }()

    // MARK: - Animation

    private func animate(duration: TimeInterval, velocity: CGFloat = 0, damping: CGFloat = 0.92, _ changes: @escaping () -> Void, completion: @escaping () -> Void = {}) {
        if phase != .switcher { phase = .settling }
        refresh.start()
        // nothing reaches the apps while they move
        overlay.isHidden = false
        let timing = UISpringTimingParameters(dampingRatio: damping, initialVelocity: CGVector(dx: velocity, dy: 0))
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.isUserInteractionEnabled = false
        animator.addAnimations(changes)
        animator.addCompletion { [weak self] _ in
            let isLatest = self?.animator === animator
            if isLatest { self?.animator = nil }
            completion()
            // unless the completion moved something on
            guard let self, isLatest, self.animator == nil else { return }
            if self.phase == .settling { self.settle() } else if self.phase == .switcher { self.stopRefresh() }
        }
        self.animator = animator
        animator.startAnimation()
    }

    private func stopRefresh() {
        if let report = refresh.stop() { log(report) }
    }

    /// Jumps to the end of whatever is moving, so a new pull never waits for the last one.
    private func finishAnimations() {
        // ending one can start another (a closed card, then the row closing up)
        for _ in 0..<4 {
            guard let animator, animator.state == .active else { return }
            animator.stopAnimation(false)
            animator.finishAnimation(at: .end)
        }
    }

    /// Does something new while the last switch may still be moving. That one ends at once, and what is on screen glides
    /// from where it was seen into the new movement, so that nothing jumps under the finger.
    private func takeOver(_ body: () -> Void) {
        guard let animator, animator.state == .active else { return body() }
        let seen = apps.values.compactMap { app -> (UIView, CATransform3D)? in
            guard !app.view.isHidden, let shown = app.view.layer.presentation() else { return nil }
            return (app.view, shown.transform)
        }
        body()
        var isGliding = false
        for (view, was) in seen where !view.isHidden && view.superview != nil {
            let now = view.layer.transform
            for (key, difference, least) in [("transform.translation.x", was.m41 - now.m41, 0.5), ("transform.translation.y", was.m42 - now.m42, 0.5),
                                             ("transform.scale", was.m11 - now.m11, 0.002)] where abs(difference) > least {
                let glide = CABasicAnimation(keyPath: key)
                glide.isAdditive = true
                glide.fromValue = difference
                glide.toValue = 0
                glide.duration = 0.28
                glide.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
                view.layer.add(glide, forKey: "td." + key)
                isGliding = true
            }
        }
        if isGliding { log("took over a switch that was still moving") }
    }

    /// The state between switches: the current app fills the screen, the others are hidden and keep running.
    private func settle() {
        phase = .resting
        stopRefresh()
        for (uuid, app) in apps {
            let view = app.view
            view.transform = .identity
            view.alpha = 1
            view.isHidden = uuid != order.current
            view.layer.cornerRadius = 0
            app.controller?.appSceneVC?.setHidden(uuid != order.current)
            apps[uuid]?.hidden = uuid == order.current ? nil : app.hidden ?? Date()
        }
        if let current = order.current, let app = apps[current] {
            wake(current)
            host.bringSubviewToFront(app.view)
        }
        dim.isHidden = true
        dim.alpha = 0
        backdrop.isHidden = true
        backdrop.effect = nil
        overlay.close()
        labels.removeAll()
        handle.isHidden = order.reachable.isEmpty
        handle.rest()
        handle.superview?.bringSubviewToFront(handle)
        save()
        followStatusBar()
        logSound()
        guard let current = order.current, let app = apps[current] else { return }
        let floats = toFloat == current
        toFloat = nil
        if app.isAsleep {
            reopen(app)
        } else if floats, let controller = app.controller {
            log("\(app.name) to the small window")
            smallWindow?.start(controller)
        }
    }

    // MARK: - Pulling the handle

    @objc private func handlePulled(_ gesture: UIPanGestureRecognizer) {
        let inward: CGFloat = handle.position.onRight ? -1 : 1
        let distance = max(0, gesture.translation(in: gesture.view?.window).x * inward)
        switch gesture.state {
        case .began:
            takeOver {
                finishAnimations()
                guard phase == .resting, let target = order.pullTarget else {
                    gesture.isEnabled = false
                    gesture.isEnabled = true
                    return
                }
                beginPull(to: target)
                movePull(distance)
            }
        case .changed:
            guard phase == .pulling else { return }
            movePull(distance)
        case .ended:
            guard phase == .pulling, let target = pullTarget else { return }
            let velocity = gesture.velocity(in: gesture.view?.window).x * inward
            let width = host.bounds.width
            let switches = StagePull.switches(distance: distance, velocity: velocity, width: width)
            endPull()
            finishPull(to: target, switches: switches, distance: distance, velocity: velocity, width: width)
        case .cancelled, .failed:
            guard phase == .pulling, let target = pullTarget else { return }
            endPull()
            finishPull(to: target, switches: false, distance: pullDistance, velocity: 0, width: host.bounds.width)
        default:
            break
        }
    }

    private func beginPull(to target: StagePlace) {
        phase = .pulling
        refresh.start()
        tick.prepare()
        thump.prepare()
        pullTarget = target
        host.window?.endEditing(true)
        overlay.isHidden = false
        handle.superview?.bringSubviewToFront(handle)
        handle.wake()
        if let current = order.current, let app = apps[current] { round(app.view) }
        if case .app(let uuid) = target, let app = apps[uuid] {
            dim.isHidden = false
            host.bringSubviewToFront(dim)
            host.bringSubviewToFront(app.view)
            round(app.view)
            app.view.alpha = 1
            app.view.isHidden = false
            wake(uuid)
        }
        movePull(0)
    }

    private func movePull(_ distance: CGFloat) {
        guard let target = pullTarget else { return }
        pullDistance = distance
        place(pull: distance, from: order.current, to: target)
        guard distance > 56, distance < host.bounds.width * 0.6 else {
            endPull()
            return
        }
        if abs(distance - holdDistance) > 6 || holdTimer == nil {
            holdDistance = distance
            wait(0.26) { [weak self] in
                // after a stutter this comes before the finger's movements that are still waiting, so those get their turn first
                self?.wait(0.07) { [weak self] in
                    guard let self, self.phase == .pulling else { return }
                    self.endPull()
                    self.enterSwitcher()
                }
            }
        }
    }

    /// Until the finger moves on or is lifted.
    private func wait(_ seconds: TimeInterval, then act: @escaping @MainActor () -> Void) {
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in
            MainActor.assumeIsolated { act() }
        }
    }

    /// The new app slides in from the handle's side with the finger. Going home, the app slides away instead.
    private func place(pull distance: CGFloat, from current: String?, to target: StagePlace) {
        let width = host.bounds.width
        let inward: CGFloat = handle.position.onRight ? -1 : 1
        let progress = StagePull.progress(distance: distance, width: width)
        let currentView = current.flatMap { apps[$0]?.view }
        switch target {
        case .home:
            currentView?.transform = CGAffineTransform(translationX: inward * distance, y: 0)
        case .app(let uuid):
            apps[uuid]?.view.transform = CGAffineTransform(translationX: -inward * (width - distance), y: 0)
            currentView?.transform = CGAffineTransform(translationX: inward * distance * 0.3, y: 0)
            dim.alpha = 0.4 * progress
        }
    }

    private func endPull() {
        holdTimer?.invalidate()
        holdTimer = nil
        holdDistance = 0
    }

    private func finishPull(to target: StagePlace, switches: Bool, distance: CGFloat, velocity: CGFloat, width: CGFloat) {
        let remaining = switches ? width - distance : distance
        let relative = remaining > 1 ? min(12, abs(velocity) / remaining) : 0
        let end: CGFloat = switches ? width : 0
        let current = order.current
        // no overshoot: past the edge there is nothing to show
        animate(duration: 0.36, velocity: relative, damping: 1) { [self] in
            place(pull: end, from: current, to: target)
        }
        if switches {
            order.go(to: target)
            log("switched to \(describe(target))")
            tick.impactOccurred()
        }
        pullTarget = nil
    }

    /// The whole pull, without a finger.
    private func jump(to target: StagePlace) {
        beginPull(to: target)
        endPull()
        finishPull(to: target, switches: true, distance: 0, velocity: 0, width: host.bounds.width)
    }

    // MARK: - Moving the handle

    /// The handle is the only way out of an app. Whatever was laid over it, hid it or left it beside the screen since the last
    /// switch, it comes back within a second, and the log says what it was.
    private func keepHandle() {
        guard phase == .resting, !order.reachable.isEmpty, let window = host.window, window.rootViewController?.presentedViewController == nil else { return }
        var wrong: String?
        if handle.superview !== window {
            wrong = "was in another window"
            window.addSubview(overlay)
            overlay.frame = window.bounds
            window.addSubview(handle)
        } else if handle.isHidden || handle.alpha < 1 {
            wrong = "was hidden"
        } else if let index = window.subviews.firstIndex(of: handle),
                  let over = window.subviews[(index + 1)...].last(where: { !$0.isHidden && $0.alpha > 0.01 && $0.frame.contains(handle.center) }) {
            wrong = "was under \(type(of: over))"
        }
        if window.bounds.size != laidOutSize || !window.bounds.contains(handle.center) {
            let isMoving = handle.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } ?? false
            if !isMoving {
                wrong = wrong ?? "was placed for a screen of \(Int(laidOutSize.width)) by \(Int(laidOutSize.height))"
                laidOutSize = window.bounds.size
                placeHandle(savedHandlePosition, in: window.bounds.size)
            }
        }
        guard let wrong else { return }
        handle.isHidden = false
        handle.alpha = 1
        window.bringSubviewToFront(handle)
        if wrong != loggedHandle {
            loggedHandle = wrong
            log("the handle \(wrong), it is back")
        }
    }

    private var savedHandlePosition: StageHandlePosition {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "TDHandleFraction") != nil else { return StageHandlePosition() }
        return StageHandlePosition(onRight: defaults.bool(forKey: "TDHandleOnRight"), fraction: defaults.double(forKey: "TDHandleFraction"))
    }

    private func placeHandle(_ position: StageHandlePosition, in size: CGSize) {
        handle.position = position
        handle.center = position.center(in: size, handleWidth: handle.bounds.width)
    }

    @objc private func handleMoved(_ gesture: UILongPressGestureRecognizer) {
        guard let window = handle.window else { return }
        let point = gesture.location(in: window)
        switch gesture.state {
        case .began:
            guard phase == .resting else { return }
            handle.wake(moving: true)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .changed:
            guard phase == .resting else { return }
            handle.center = point
        case .ended, .cancelled:
            guard phase == .resting else { return }
            let position = StageHandlePosition.at(point, in: window.bounds.size)
            UserDefaults.standard.set(position.onRight, forKey: "TDHandleOnRight")
            UserDefaults.standard.set(Double(position.fraction), forKey: "TDHandleFraction")
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                self.placeHandle(position, in: window.bounds.size)
            }
            handle.rest()
        default:
            break
        }
    }

    // MARK: - The switcher

    @objc private func handleTapped() {
        takeOver {
            finishAnimations()
            switch phase {
            case .resting:
                // with one app open there is only one place to go. Pulling and holding still shows its card
                if order.reachable.count == 1, let target = order.pullTarget { jump(to: target) } else { enterSwitcher() }
            case .switcher: leaveSwitcher(to: order.place)
            default: break
            }
        }
    }

    private func enterSwitcher() {
        guard !order.reachable.isEmpty else { return }
        toFloat = nil
        host.window?.endEditing(true)
        thump.impactOccurred()
        phase = .switcher
        pullTarget = nil
        cardOrder = order.reachable
        cards = StageCards(size: host.bounds.size, count: cardOrder.count)
        scroll = 0

        backdrop.isHidden = false
        host.sendSubviewToBack(backdrop)
        dim.isHidden = true
        overlay.open()
        handle.isHidden = true
        statusBar.show(.lightContent, isHidden: false)

        labels.removeAll()
        // the first card goes on top, so it is lifted last
        for uuid in cardOrder.reversed() {
            guard let app = apps[uuid] else { continue }
            let label = StageCardLabel(name: app.name, icon: app.info?.iconIsDarkIcon(LCUtils.appGroupUserDefault.bool(forKey: "darkModeIcon")))
            label.alpha = 0
            if smallWindow != nil, !app.isAsleep {
                label.offerSmallWindow { [weak self] in self?.floatCard(uuid) }
            }
            labels[uuid] = label
            overlay.addSubview(label)
            round(app.view)
            host.bringSubviewToFront(app.view)
            if app.view.isHidden {
                // comes in from its place beside the screen, not from nowhere
                let index = CGFloat(cardOrder.firstIndex(of: uuid) ?? 0) + (order.current == nil ? 1 : 0)
                app.view.transform = CGAffineTransform(translationX: index * cards.size.width, y: 0)
                app.view.alpha = 1
                app.view.isHidden = false
            }
        }
        layoutLabels()
        log("switcher, \(cardOrder.count) open")
        animate(duration: 0.42) { [self] in
            backdrop.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            overlay.home.alpha = 1
            labels.values.forEach { $0.alpha = 1 }
            layoutCards()
        }
    }

    private func layoutCards(lift: CGFloat = 0) {
        for (index, uuid) in cardOrder.enumerated() {
            guard let app = apps[uuid] else { continue }
            let x = cards.offset(of: index, scroll: scroll)
            let y = cardY + (uuid == liftedCard ? lift : 0)
            app.view.transform = CGAffineTransform(translationX: x, y: y).scaledBy(x: cards.scale, y: cards.scale)
        }
        layoutLabels(lift: lift)
    }

    private var cardY: CGFloat { cards.size.width > cards.size.height ? 8 : -6 }

    private func layoutLabels(lift: CGFloat = 0) {
        let top = cards.size.height * (1 - cards.scale) / 2 + cardY
        for (index, uuid) in cardOrder.enumerated() {
            guard let label = labels[uuid] else { continue }
            let width = cards.size.width * cards.scale
            let y = top - 38 + (uuid == liftedCard ? lift : 0)
            label.bounds = CGRect(x: 0, y: 0, width: width, height: 28)
            label.center = CGPoint(x: cards.size.width / 2 + cards.offset(of: index, scroll: scroll), y: y + 14)
        }
    }

    @objc private func overlayTapped(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: overlay).x - cards.size.width / 2
        takeOver {
            finishAnimations()
            guard phase == .switcher else { return }
            if let index = cards.card(at: x, scroll: scroll), cardOrder.indices.contains(index) {
                leaveSwitcher(to: .app(cardOrder[index]))
            } else {
                leaveSwitcher(to: order.place)
            }
        }
    }

    @objc private func overlayPanned(_ gesture: UIPanGestureRecognizer) {
        guard phase == .switcher else { return }
        let translation = gesture.translation(in: overlay)
        let velocity = gesture.velocity(in: overlay)
        switch gesture.state {
        case .began:
            takeOver { finishAnimations() }
            guard phase == .switcher else { return }
            refresh.start()
            scrollStart = scroll
            liftedCard = nil
            if abs(velocity.y) > abs(velocity.x) {
                let x = gesture.location(in: overlay).x - cards.size.width / 2
                if let index = cards.card(at: x, scroll: scroll), cardOrder.indices.contains(index) {
                    liftedCard = cardOrder[index]
                }
            }
        case .changed:
            if liftedCard != nil {
                layoutCards(lift: translation.y < 0 ? translation.y : translation.y * 0.2)
            } else {
                scroll = cards.scroll(from: scrollStart, translation: translation.x)
                layoutCards()
            }
        case .ended, .cancelled, .failed:
            if let uuid = liftedCard {
                let closes = gesture.state == .ended && translation.y + velocity.y * 0.15 < -cards.size.height * 0.22
                if closes, let app = apps[uuid] {
                    closeCard(app)
                } else {
                    animate(duration: 0.3) { [self] in layoutCards() } completion: { [weak self] in self?.liftedCard = nil }
                }
            } else {
                scroll = CGFloat(cards.resting(scroll: scroll, velocity: velocity.x))
                animate(duration: 0.38) { [self] in layoutCards() }
            }
        default:
            break
        }
    }

    private func closeCard(_ app: App) {
        let distance = -cards.size.height
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        animate(duration: 0.28) { [self] in
            layoutCards(lift: distance)
            labels[app.uuid]?.alpha = 0
        } completion: { [weak self] in
            guard let self else { return }
            self.liftedCard = nil
            app.view.isHidden = true
            self.covers[app.uuid] = nil
            self.resting[app.uuid] = nil
            self.order.close(app.uuid)
            self.removeCard(app.uuid)
            self.apps[app.uuid] = nil
            self.log("\(app.name) closed, \(self.apps.count) open")
            self.save()
            // its process ends a moment later, and appExited takes the view away
            if let controller = app.controller { controller.closeWindow() } else { app.view.removeFromSuperview() }
        }
    }

    /// For a backup: nothing may be writing then.
    func closeAll() {
        finishAnimations()
        guard !apps.isEmpty else { return }
        log("closing all \(apps.count)")
        if order.floating != nil { smallWindow?.stop(false) }
        let open = Array(apps.values)
        apps = [:]
        covers = [:]
        resting = [:]
        opening = []
        for app in open {
            order.close(app.uuid)
            app.view.isHidden = true
            if let controller = app.controller { controller.closeWindow() } else { app.view.removeFromSuperview() }
        }
        settle()
    }

    private func removeCard(_ uuid: String) {
        guard let index = cardOrder.firstIndex(of: uuid) else { return }
        cardOrder.remove(at: index)
        labels.removeValue(forKey: uuid)?.removeFromSuperview()
        cards.count = cardOrder.count
        scroll = min(scroll, CGFloat(max(0, cardOrder.count - 1)))
        if cardOrder.isEmpty {
            leaveSwitcher(to: .home)
        } else {
            animate(duration: 0.34) { [self] in layoutCards() }
        }
    }

    private func leaveSwitcher() {
        settle()
    }

    private func leaveSwitcher(to place: StagePlace) {
        guard phase == .switcher else { return }
        finishAnimations()
        liftedCard = nil
        order.go(to: place)
        log("switcher closed, \(describe(place))")
        phase = .settling
        if case .app(let uuid) = place, let app = apps[uuid] {
            host.bringSubviewToFront(app.view)
        }
        let chosen = order.current
        animate(duration: 0.38) { [self] in
            for uuid in cardOrder {
                guard let app = apps[uuid] else { continue }
                if uuid == chosen {
                    app.view.transform = .identity
                } else if chosen == nil {
                    app.view.transform = app.view.transform.translatedBy(x: 0, y: cards.size.height * 1.2)
                } else {
                    app.view.alpha = 0
                }
            }
            labels.values.forEach { $0.alpha = 0 }
            overlay.home.alpha = 0
            backdrop.effect = nil
        }
    }

    // MARK: - Apps that rest

    /// Once a second. An app that may rest does so when it has been out of sight for a while and plays nothing.
    private func letRest() {
        guard phase == .resting, !isAway, !isAskingForSound, let chosen = UserDefaults.standard.stringArray(forKey: StageRest.key), !chosen.isEmpty else { return }
        let given = UserDefaults.standard.double(forKey: "TDRestPatience"), patience = given > 0 ? given : StageRest.patience
        let ready = { [weak self] () -> [App] in
            guard let self, self.phase == .resting, !self.isAway else { return [] }
            return self.apps.values.filter { app in
                chosen.contains(app.bundle) && !app.isAsleep && app.uuid != self.order.current && app.uuid != self.order.floating && self.resting[app.uuid] == nil
                    && self.covers[app.uuid] == nil && app.hidden.map { Date().timeIntervalSince($0) >= patience } == true && app.controller?.appSceneVC?.isPlaying == false
            }
        }
        guard !ready().isEmpty else { return }
        isAskingForSound = true
        // the answer comes from another process: never waited for on the main thread
        DispatchQueue.global(qos: .utility).async {
            let isSound = AVAudioSession.sharedInstance().isOtherAudioPlaying
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let isSoundKnown = self.apps.values.contains { $0.controller?.appSceneVC?.isPlaying == true }
                for app in ready() {
                    guard let scene = app.controller?.appSceneVC, let hidden = app.hidden,
                          StageRest.begins(hiddenFor: Date().timeIntervalSince(hidden), patience: patience, isPlaying: scene.isPlaying, says: scene.saysWhenItPlays,
                                           isSound: isSound, isSoundKnown: isSoundKnown) else { continue }
                    self.rest(app, scene)
                }
                // asked again in some seconds, not every second, while something plays
                DispatchQueue.main.asyncAfter(deadline: .now() + min(5, patience)) { self.isAskingForSound = false }
            }
        }
    }

    private func rest(_ app: App, _ scene: AppSceneViewController) {
        // iOS may take the picture of an app that rests, so its icon and name are over it until it is back
        let card = makeSleeper(uuid: app.uuid, name: app.name, info: app.info)
        card.isUserInteractionEnabled = false
        card.isOpening = true
        card.frame = app.view.bounds
        app.view.addSubview(card)
        resting[app.uuid] = (card, Date(), scene.workSoFar)
        scene.setResting(true)
        log("\(app.name) rests\(scene.workSoFar.map { String(format: ", it worked %.1f s in %.0f min", $0, Date().timeIntervalSince(app.opened) / 60) } ?? "")")
    }

    /// Before it is seen again, so that it is there when it arrives.
    private func wake(_ uuid: String) {
        guard let was = resting.removeValue(forKey: uuid), let app = apps[uuid] else { return }
        apps[uuid]?.hidden = order.current == uuid ? nil : Date()
        app.controller?.appSceneVC?.setResting(false)
        var worked = ""
        if let before = was.work, let now = app.controller?.appSceneVC?.workSoFar { worked = String(format: ", it worked %.1f s meanwhile", max(0, now - before)) }
        log("\(app.name) is back after \(Int(Date().timeIntervalSince(was.since))) s of rest\(worked)")
        UIView.animate(withDuration: 0.22, delay: 0.35, options: .allowUserInteraction) {
            was.card.alpha = 0
        } completion: { _ in
            was.card.removeFromSuperview()
        }
    }

    // MARK: - Apps iOS closed

    @objc private func left() {
        isAway = true
        wentAway = Date()
        tell("io.github.seifonyx.tandem.left")
        save()
        for uuid in order.recents { log("left with \(describe(.app(uuid)))\(apps[uuid]?.isAsleep == true ? ", asleep" : "")\(order.current == uuid ? ", on screen" : "")\(apps[uuid]?.controller?.appSceneVC?.playerNote ?? "")") }
    }

    @objc private func cameBack() {
        isAway = false
        returned = Date()
        tell("io.github.seifonyx.tandem.back")
        // coming back, iOS may have woken them
        for uuid in resting.keys { apps[uuid]?.controller?.appSceneVC?.setResting(true) }
        drawAgain()
        // iOS says which apps it closed in the first moment after this
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.phase == .resting else { return }
            if let current = self.order.current, let app = self.apps[current], app.isAsleep { self.reopen(app) }
        }
    }

    /// For an update while nobody is there (UpdateManager). `appExited` then finds it ended while Tandem was away, so its card stays.
    func endForUpdate(_ bundle: String) -> Bool {
        let open = apps.values.filter { $0.bundle == bundle && !$0.isAsleep }
        guard isAway, let wentAway, !open.isEmpty, open.allSatisfy({ app in
            guard let scene = app.controller?.appSceneVC, app.uuid != order.floating else { return false }
            return StageRest.mayEnd(awayFor: Date().timeIntervalSince(wentAway), isPlaying: scene.isPlaying, says: scene.saysWhenItPlays,
                                    canReopen: reopening?.remembers(bundle) == true)
        }) else { return false }
        for app in open {
            log("\(app.name) ends for its update, it opens again when it is next on screen")
            app.controller?.appSceneVC?.terminate()
        }
        return true
    }

    /// To the open websites (WebsiteApp/Awake.swift): an app inside Tandem isn't told by iOS that Tandem was left.
    private func tell(_ what: String) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(what as CFString), nil, nil, true)
    }

    /// An app could stay black after Tandem was away until the person switched away from it and back (27 December 2026). This is the
    /// part of a switch that shows it anew, for one picture, while iOS still zooms Tandem in.
    private func drawAgain() {
        guard phase == .resting, let current = order.current, let app = apps[current], !app.isAsleep, covers[current] == nil else { return }
        app.view.isHidden = true
        CATransaction.flush()
        DispatchQueue.main.async { [weak self, weak view = app.view] in
            guard let self, self.phase == .resting else { return }
            view?.isHidden = self.order.current != current
        }
    }

    private func howItEnded(_ app: App, onScreen: Bool) -> StageEnd {
        let now = Date()
        let seen = reopening?.lastSeen(app.uuid)
        let whileAway = StageEnd.wasAway(isAway: self.isAway, returned: returned, lastAlive: seen?.alive, now: now)
        let lasted = (seen.map { max($0.alive, app.opened) } ?? now).timeIntervalSince(app.opened)
        let end = StageEnd.of(onScreen: onScreen, whileAway: whileAway, canReopen: reopening?.remembers(app.bundle) ?? false,
                              reopenedFor: app.isReopened ? lasted : nil)
        var parts = ["\(app.name) ended by itself", whileAway ? "while Tandem was away" : onScreen ? "on screen" : "behind another app"]
        if let seen {
            parts.append("last alive \(Self.clock.string(from: seen.alive))")
            parts.append(seen.background.map { "told of the background \(Self.clock.string(from: $0))" } ?? "never told of the background")
            parts.append("playing: \(seen.isPlaying)")
            parts.append("files that may stay locked: \(seen.files)")
            parts.append("it used \(seen.memory) MB")
        }
        parts.append(end == .asleep ? "keeps its card" : "gone")
        log(parts.joined(separator: ", "))
        return end
    }

    /// The card takes the app's place, wherever that is at this moment, so nothing on screen jumps.
    private func fallAsleep(_ app: App) {
        let view = app.view
        let sleeper = makeSleeper(uuid: app.uuid, name: app.name, info: app.info)
        sleeper.bounds = view.bounds
        sleeper.center = view.center
        sleeper.layer.cornerCurve = view.layer.cornerCurve
        sleeper.layer.cornerRadius = view.layer.cornerRadius
        sleeper.alpha = view.alpha
        sleeper.isHidden = view.isHidden
        sleeper.transform = view.transform
        if view.superview === host { host.insertSubview(sleeper, aboveSubview: view) } else { host.addSubview(sleeper) }
        view.removeFromSuperview()
        var app = app
        app.controller = nil
        app.sleeper = sleeper
        app.ended = Date()
        apps[app.uuid] = app
        resting[app.uuid] = nil
        labels[app.uuid]?.withdrawSmallWindow()
        if phase == .resting { settle() }
    }

    private func makeSleeper(uuid: String, name: String, info: LCAppInfo?) -> StageSleeper {
        let sleeper = StageSleeper(name: name, icon: info?.iconIsDarkIcon(LCUtils.appGroupUserDefault.bool(forKey: "darkModeIcon")))
        sleeper.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sleeper.onTap = { [weak self] in
            guard let self, self.phase == .resting, self.order.current == uuid, let app = self.apps[uuid] else { return }
            self.reopen(app)
        }
        return sleeper
    }

    private func reopen(_ app: App) {
        guard !isAway, app.isAsleep, let reopening, !opening.contains(app.uuid) else { return }
        guard reopening.remembers(app.bundle) else {
            // removed from Tandem since
            forget(app)
            return
        }
        opening.insert(app.uuid)
        app.sleeper?.isOpening = true
        log("opening \(app.name) again")
        // the old process still holds the app's data for a moment
        let wait = StageStart.wait(ended: app.ended, lastAlive: reopening.lastSeen(app.uuid)?.alive, now: Date())
        Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            var isOpen = await reopening.open(app.bundle, app.uuid)
            if isOpen { try? await Task.sleep(nanoseconds: 10_000_000_000) }
            guard let self, self.opening.contains(app.uuid) else { return }
            // no view came of it
            isOpen = self.apps[app.uuid]?.isAsleep == false
            self.opening.remove(app.uuid)
            self.apps[app.uuid]?.sleeper?.isOpening = false
            if !isOpen { self.log("\(app.name) did not open again") }
        }
    }

    /// The app is open again: it goes where its card is, under it, and the card fades once the app has drawn itself.
    private func wakeUp(_ app: App, from sleeper: StageSleeper) {
        let view = app.view
        view.bounds = CGRect(origin: .zero, size: host.bounds.size)
        view.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        view.layer.cornerCurve = sleeper.layer.cornerCurve
        view.layer.cornerRadius = sleeper.layer.cornerRadius
        view.alpha = sleeper.alpha
        view.isHidden = sleeper.isHidden
        view.transform = sleeper.transform
        if sleeper.superview === host { host.insertSubview(view, aboveSubview: sleeper) }
        sleeper.removeFromSuperview()
        sleeper.transform = .identity
        sleeper.alpha = 1
        sleeper.isHidden = false
        sleeper.layer.cornerRadius = 0
        cover(app, with: sleeper)
        log("\(app.name) is open again, \(apps.count) open")
        if phase == .resting { settle() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.unproven == app.uuid else { return }
            self.unproven = nil
            self.save()
        }
    }

    /// The app's icon and name over it while it starts: it goes as soon as the app has drawn itself.
    private func cover(_ app: App, with sleeper: StageSleeper) {
        let uuid = app.uuid, began = Date()
        sleeper.isUserInteractionEnabled = false
        sleeper.isOpening = true
        sleeper.frame = app.view.bounds
        app.view.addSubview(sleeper)
        covers[uuid] = sleeper
        Task { [weak self] in
            while let self, self.covers[uuid] === sleeper {
                let waited = Date().timeIntervalSince(began)
                let hasDrawn = self.apps[uuid]?.controller?.appSceneVC?.hasDrawn
                if StageStart.isOver(waited: waited, hasDrawn: hasDrawn) {
                    self.covers[uuid] = nil
                    self.log("\(app.name) \(hasDrawn == true ? "was there" : "did not say when it was there, shown") after \(String(format: "%.1f", waited)) s\(self.apps[uuid]?.controller?.appSceneVC?.startNote ?? "")")
                    break
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            UIView.animate(withDuration: 0.22, delay: 0, options: .allowUserInteraction) {
                sleeper.alpha = 0
            } completion: { _ in
                sleeper.removeFromSuperview()
            }
        }
    }

    private func forget(_ app: App) {
        apps[app.uuid] = nil
        order.close(app.uuid)
        app.view.removeFromSuperview()
        settle()
    }

    private static let openKey = "TDOpenApps", onScreenKey = "TDOnScreen"

    private func save() {
        let open: [[String: String]] = order.recents.compactMap { uuid in
            guard let app = apps[uuid], reopening?.remembers(app.bundle) == true else { return nil }
            return ["uuid": uuid, "bundle": app.bundle, "name": app.name]
        }
        let defaults = UserDefaults.standard
        defaults.set(open, forKey: Self.openKey)
        let onScreen = order.current.flatMap { uuid in open.contains { $0["uuid"] == uuid } && uuid != unproven ? uuid : nil }
        defaults.set(onScreen, forKey: Self.onScreenKey)
    }

    /// The apps that were open when Tandem itself ended, as cards. The one that was on screen opens again, unless
    /// something else has been opened first.
    func restore() {
        guard Self.isEnabled, let reopening, apps.isEmpty else { return }
        let defaults = UserDefaults.standard
        let onScreen = defaults.string(forKey: Self.onScreenKey)
        let open = (defaults.array(forKey: Self.openKey) as? [[String: String]] ?? []).filter { reopening.remembers($0["bundle"] ?? "") }
        guard !open.isEmpty else { return }
        attachIfNeeded()
        for entry in open {
            guard let uuid = entry["uuid"], let bundle = entry["bundle"], let name = entry["name"], apps[uuid] == nil else { continue }
            let info = AppInfoProvider.shared.findAppInfo(appName: name, dataUUID: uuid)
            let sleeper = makeSleeper(uuid: uuid, name: name, info: info)
            sleeper.frame = host.bounds
            sleeper.isHidden = true
            host.addSubview(sleeper)
            apps[uuid] = App(uuid: uuid, bundle: bundle, name: name, info: info, sleeper: sleeper)
            order.remember(uuid)
        }
        log("\(apps.count) from last time\(onScreen.flatMap { apps[$0] }.map { ", \($0.name) on screen" } ?? "")")
        if let onScreen, apps[onScreen] != nil {
            unproven = onScreen
            order.open(onScreen)
        }
        // it comes up like any app that is opened, and opens again once its card is there
        if let onScreen, let app = apps[onScreen] { appear(app) } else { settle() }
    }

    // MARK: - The small window

    private func floatCard(_ uuid: String) {
        guard phase == .switcher, apps[uuid]?.isAsleep == false else { return }
        toFloat = uuid
        // one at a time
        if order.floating != nil { smallWindow?.stop(false) }
        leaveSwitcher(to: .app(uuid))
    }

    /// The app's picture is in the small window now, so what is behind it shows.
    @objc public func floatStarted(_ controller: DecoratedAppSceneViewController) {
        guard let app = apps.values.first(where: { $0.controller === controller }) else { return }
        finishAnimations()
        if phase == .switcher { leaveSwitcher() }
        order.float(app.uuid)
        log("\(app.name) in the small window, on screen: \(describe(order.place))")
        settle()
    }

    /// Restored: the app fills the screen again. Closed: it stays open behind the others.
    @objc(floatEnded:restore:) public func floatEnded(_ controller: DecoratedAppSceneViewController, restore: Bool) {
        guard let app = apps.values.first(where: { $0.controller === controller }), order.floating == app.uuid else { return }
        log("\(app.name) out of the small window, \(restore ? "back on screen" : "closed")")
        guard restore else {
            order.land()
            if phase == .resting { settle() }
            return
        }
        finishAnimations()
        if phase == .switcher { leaveSwitcher() }
        order.open(app.uuid)
        appear(app)
    }

    // MARK: - The status bar

    /// Looks a few times a second what the app on screen asks for.
    private func followStatusBar() {
        statusBarTimer?.invalidate()
        statusBarTimer = nil
        guard let current = order.current, apps[current] != nil else {
            statusBar.release()
            return
        }
        let look = { @MainActor [weak self] in
            guard let self, self.phase != .switcher, let current = self.order.current, let app = self.apps[current] else { return }
            // its card is dark, whatever the app under it is going to be
            guard self.covers[current] == nil, let scene = app.controller?.appSceneVC else {
                self.statusBar.show(.lightContent, isHidden: false)
                return
            }
            let bar = scene.appStatusBar
            var style = UIStatusBarStyle.default, asked = "can't be asked"
            if let isLight = bar.isLight {
                style = isLight ? .lightContent : .darkContent
                asked = isLight ? "light" : "dark"
            }
            self.statusBar.show(style, isHidden: bar.isHidden)
            let line = "status bar: \(app.name) \(asked)\(bar.isHidden ? ", hidden" : "")"
            if line != self.loggedStatusBar {
                self.loggedStatusBar = line
                self.log(line)
            }
        }
        look()
        let timer = Timer(timeInterval: 0.25, repeats: true) { _ in MainActor.assumeIsolated { look() } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        statusBarTimer = timer
    }

    // MARK: - Log

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private func describe(_ place: StagePlace) -> String {
        switch place {
        case .home: return "home"
        case .app(let uuid): return apps[uuid]?.name ?? uuid
        }
    }

    private func log(_ message: String) {
        TandemLog.write("stage: \(message)")
    }

    /// Whether music is still playing a second after a switch: the thing a switch must never stop.
    private func logSound() {
        soundCheck?.cancel()
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.phase == .resting else { return }
            let place = "on screen: \(self.describe(self.order.place)), \(self.apps.count) open"
            // the answer comes from another process: never waited for here, where the next pull may begin
            DispatchQueue.global(qos: .utility).async {
                TandemLog.write("stage: \(place), sound playing: \(AVAudioSession.sharedInstance().isOtherAudioPlaying)")
            }
        }
        soundCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: check)
    }
}

/// Opening an app again after iOS closed it. Apps are known by their bundle's folder and their container.
@available(iOS 16.0, *)
@MainActor struct StageReopening {
    var remembers: @MainActor (_ bundle: String) -> Bool
    var open: @MainActor (_ bundle: String, _ uuid: String) async -> Bool
    var lastSeen: @MainActor (_ uuid: String) -> StageLastSeen?
}

/// Picture in picture. `stop` with true brings the app back on screen.
@available(iOS 16.0, *)
@MainActor struct StageSmallWindow {
    var start: @MainActor (DecoratedAppSceneViewController) -> Void
    var stop: @MainActor (_ restore: Bool) -> Void
}

/// Asks for the screen's full 120 pictures a second while something moves. iOS picks fewer by itself when a movement is slow.
/// It also counts them: a picture that comes late is a stutter, and the log then says so.
@available(iOS 16.0, *)
@MainActor private final class StageRefresh: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var longest: CFTimeInterval = 0
    private var pictures = 0
    private var late = 0

    func start() {
        guard link == nil else { return }
        (last, longest, pictures, late) = (0, 0, 0, 0)
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        if UIScreen.main.maximumFramesPerSecond > 60 {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        }
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// How it went, for the log. Nil when nothing was moving.
    func stop() -> String? {
        guard let link else { return nil }
        link.invalidate()
        self.link = nil
        return pictures > 0 ? "moved with \(pictures) pictures, \(late) late, the longest took \(Int(longest * 1000)) ms" : nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        if last > 0 {
            let took = link.timestamp - last
            pictures += 1
            longest = max(longest, took)
            if took > 0.025 { late += 1 }
        }
        last = link.timestamp
    }
}

// MARK: - The handle

/// A small bar on the edge of the screen. Only it takes touches; everywhere else belongs to the app.
@available(iOS 16.0, *)
private final class StageHandle: UIView {
    var position = StageHandlePosition()
    var onActivate: (() -> Void)?

    private let bar = UIView()
    private var restTimer: Timer?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 24, height: 108))
        // a fully clear view would let the touch through to the app under it
        backgroundColor = UIColor(white: 0.5, alpha: 0.02)
        isExclusiveTouch = true
        bar.isUserInteractionEnabled = false
        bar.backgroundColor = UIColor(white: 1, alpha: 0.9)
        bar.layer.borderColor = UIColor(white: 0, alpha: 0.25).cgColor
        bar.layer.borderWidth = 0.5
        bar.layer.cornerRadius = 2.5
        bar.alpha = 0.35
        addSubview(bar)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "td.stage.handle".loc
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        bar.bounds = CGRect(x: 0, y: 0, width: 5, height: 52)
        bar.center = CGPoint(x: position.onRight ? bounds.width - 7 : 7, y: bounds.midY)
    }

    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        wake()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        rest()
    }

    func wake(moving: Bool = false) {
        restTimer?.invalidate()
        setNeedsLayout()
        UIView.animate(withDuration: 0.15) {
            self.bar.alpha = 1
            self.bar.transform = moving ? CGAffineTransform(scaleX: 1.8, y: 1.15) : .identity
        }
    }

    func rest() {
        setNeedsLayout()
        restTimer?.invalidate()
        restTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                UIView.animate(withDuration: 0.4) {
                    self?.bar.alpha = 0.35
                    self?.bar.transform = .identity
                }
            }
        }
    }
}

// MARK: - Over the apps

/// Covers the apps while they move and in the switcher, so no touch reaches them by accident.
@available(iOS 16.0, *)
private final class StageOverlay: UIView {
    let home = UIButton(configuration: .gray())
    var onLayout: ((CGSize) -> Void)?

    init() {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.5, alpha: 0.02)
        var configuration = UIButton.Configuration.gray()
        configuration.title = "td.stage.home".loc
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .white
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 11, leading: 22, bottom: 11, trailing: 22)
        home.configuration = configuration
        home.alpha = 0
        home.isHidden = true
        home.translatesAutoresizingMaskIntoConstraints = false
        addSubview(home)
        NSLayoutConstraint.activate([
            home.centerXAnchor.constraint(equalTo: centerXAnchor),
            home.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -14),
        ])
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?(bounds.size)
    }

    func open() {
        superview?.bringSubviewToFront(self)
        isHidden = false
        home.isHidden = false
        home.alpha = 0
    }

    func close() {
        isHidden = true
        home.alpha = 0
        home.isHidden = true
        subviews.filter { $0 is StageCardLabel }.forEach { $0.removeFromSuperview() }
    }
}

@available(iOS 16.0, *)
private final class StageCardLabel: UIView {
    private var button: UIButton?

    /// Only the button takes touches: the rest is for swiping the cards.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let button, button.frame.insetBy(dx: -8, dy: -8).contains(point), alpha > 0.5 else { return nil }
        return button
    }

    func offerSmallWindow(_ action: @escaping () -> Void) {
        let button = UIButton(type: .system, primaryAction: UIAction { _ in action() })
        button.setImage(UIImage(systemName: "pip.enter", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)), for: .normal)
        button.tintColor = .white
        button.accessibilityLabel = "td.stage.smallWindow".loc
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 40),
            button.heightAnchor.constraint(equalToConstant: 32),
        ])
        self.button = button
    }

    func withdrawSmallWindow() {
        button?.removeFromSuperview()
        button = nil
    }

    init(name: String, icon: UIImage?) {
        super.init(frame: .zero)
        let image = UIImageView(image: icon)
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        image.layer.cornerRadius = 6
        image.layer.cornerCurve = .continuous
        let label = UILabel()
        label.text = name
        label.textColor = .white
        label.font = .systemFont(ofSize: 15, weight: .semibold)
        let stack = UIStackView(arrangedSubviews: icon == nil ? [label] : [image, label])
        stack.spacing = 8
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 26),
            image.heightAnchor.constraint(equalToConstant: 26),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -46),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
