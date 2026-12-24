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
        let name: String
        let info: LCAppInfo?
        let controller: DecoratedAppSceneViewController
        var view: UIView { controller.view }
    }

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

    private var host: UIView { MultitaskDockManager.shared.windowHostingView }

    // MARK: - Apps coming and going

    @objc public func add(_ controller: DecoratedAppSceneViewController, name: String, uuid: String) {
        attachIfNeeded()
        finishAnimations()
        if phase == .switcher { leaveSwitcher() }
        let info = AppInfoProvider.shared.findAppInfo(appName: name, dataUUID: uuid)
        let app = App(uuid: uuid, name: info?.displayName() ?? name, info: info, controller: controller)
        apps[uuid] = app
        order.open(uuid)
        log("opened \(app.name), \(apps.count) open")
        // it fills the screen from the start, whatever size it was made at
        app.view.bounds = CGRect(origin: .zero, size: host.bounds.size)
        app.view.center = CGPoint(x: host.bounds.midX, y: host.bounds.midY)
        appear(app)
    }

    /// Shows an app that is already open. False when it isn't open in this mode.
    func show(uuid: String) -> Bool {
        guard let app = apps[uuid] else { return false }
        if let url = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
            UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
            app.controller.appSceneVC.openURLScheme(url)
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
            view.removeFromSuperview()
            return
        }
        finishAnimations()
        let wasOnScreen = order.current == uuid
        apps[uuid] = nil
        order.close(uuid)
        log("\(app.name) ended by itself, \(apps.count) open")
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

    private func animate(duration: TimeInterval, velocity: CGFloat = 0, _ changes: @escaping () -> Void, completion: @escaping () -> Void = {}) {
        if phase != .switcher { phase = .settling }
        // nothing reaches the apps while they move
        overlay.isHidden = false
        let timing = UISpringTimingParameters(dampingRatio: 0.92, initialVelocity: CGVector(dx: velocity, dy: 0))
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.isUserInteractionEnabled = false
        animator.addAnimations(changes)
        animator.addCompletion { [weak self] _ in
            let isLatest = self?.animator === animator
            if isLatest { self?.animator = nil }
            completion()
            // unless the completion moved something on
            guard let self, isLatest, self.animator == nil, self.phase == .settling else { return }
            self.settle()
        }
        self.animator = animator
        animator.startAnimation()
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

    /// The state between switches: the current app fills the screen, the others are hidden and keep running.
    private func settle() {
        phase = .resting
        for (uuid, app) in apps {
            let view = app.view
            view.transform = .identity
            view.alpha = 1
            view.isHidden = uuid != order.current
            view.layer.cornerRadius = 0
        }
        if let current = order.current, let app = apps[current] {
            host.bringSubviewToFront(app.view)
        }
        dim.isHidden = true
        dim.alpha = 0
        backdrop.isHidden = true
        backdrop.effect = nil
        overlay.close()
        labels.removeAll()
        handle.isHidden = apps.isEmpty
        handle.rest()
        handle.superview?.bringSubviewToFront(handle)
        logSound()
    }

    // MARK: - Pulling the handle

    @objc private func handlePulled(_ gesture: UIPanGestureRecognizer) {
        let inward: CGFloat = handle.position.onRight ? -1 : 1
        let distance = max(0, gesture.translation(in: gesture.view?.window).x * inward)
        switch gesture.state {
        case .began:
            finishAnimations()
            guard phase == .resting, let target = order.pullTarget else {
                gesture.isEnabled = false
                gesture.isEnabled = true
                return
            }
            beginPull(to: target)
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
            holdTimer?.invalidate()
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.phase == .pulling else { return }
                    self.endPull()
                    self.enterSwitcher()
                }
            }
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
        animate(duration: 0.36, velocity: relative) { [self] in
            place(pull: end, from: current, to: target)
        }
        if switches {
            order.go(to: target)
            log("switched to \(describe(target))")
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        pullTarget = nil
    }

    // MARK: - Moving the handle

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
        finishAnimations()
        switch phase {
        case .resting: enterSwitcher()
        case .switcher: leaveSwitcher(to: order.place)
        default: break
        }
    }

    private func enterSwitcher() {
        guard !apps.isEmpty else { return }
        host.window?.endEditing(true)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        phase = .switcher
        pullTarget = nil
        cardOrder = order.recents
        cards = StageCards(size: host.bounds.size, count: cardOrder.count)
        scroll = 0

        backdrop.isHidden = false
        host.sendSubviewToBack(backdrop)
        dim.isHidden = true
        overlay.open()
        handle.isHidden = true

        labels.removeAll()
        // the first card goes on top, so it is lifted last
        for uuid in cardOrder.reversed() {
            guard let app = apps[uuid] else { continue }
            let label = StageCardLabel(name: app.name, icon: app.info?.iconIsDarkIcon(LCUtils.appGroupUserDefault.bool(forKey: "darkModeIcon")))
            label.alpha = 0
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
        finishAnimations()
        guard phase == .switcher else { return }
        let x = gesture.location(in: overlay).x - cards.size.width / 2
        if let index = cards.card(at: x, scroll: scroll), cardOrder.indices.contains(index) {
            leaveSwitcher(to: .app(cardOrder[index]))
        } else {
            leaveSwitcher(to: order.place)
        }
    }

    @objc private func overlayPanned(_ gesture: UIPanGestureRecognizer) {
        guard phase == .switcher else { return }
        let translation = gesture.translation(in: overlay)
        let velocity = gesture.velocity(in: overlay)
        switch gesture.state {
        case .began:
            finishAnimations()
            guard phase == .switcher else { return }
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
            self.order.close(app.uuid)
            self.removeCard(app.uuid)
            self.apps[app.uuid] = nil
            self.log("\(app.name) closed, \(self.apps.count) open")
            // its process ends a moment later, and appExited takes the view away
            app.controller.closeWindow()
        }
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

    // MARK: - Log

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
            let playing = AVAudioSession.sharedInstance().isOtherAudioPlaying
            self.log("on screen: \(self.describe(self.order.place)), \(self.apps.count) open, sound playing: \(playing)")
        }
        soundCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: check)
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
    init(name: String, icon: UIImage?) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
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
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
