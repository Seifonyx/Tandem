//
//  StageStatusBar.swift
//  Tandem
//

import UIKit

/// The clock and battery at the top belong to Tandem's screen, so their colour is the one Tandem's screen asks for. This
/// asks for what the app on screen wants instead, while there is one.
@available(iOS 16.0, *)
@MainActor final class StageStatusBar: UIViewController {
    private weak var root: UIViewController?
    private var isActive = false
    private var style = UIStatusBarStyle.default
    private var isAway = false

    override var preferredStatusBarStyle: UIStatusBarStyle { style }
    override var prefersStatusBarHidden: Bool { isAway }
    override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation { .fade }

    /// Only the getters of the window's own first screen are answered differently, and only while an app is on screen.
    func attach(to root: UIViewController) {
        guard self.root == nil else { return }
        self.root = root
        take(#selector(getter: UIViewController.childForStatusBarStyle), of: root)
        take(#selector(getter: UIViewController.childForStatusBarHidden), of: root)
    }

    private func take(_ selector: Selector, of root: UIViewController) {
        guard let type = object_getClass(root), let method = class_getInstanceMethod(type, selector) else { return }
        typealias Getter = @convention(c) (UIViewController, Selector) -> UIViewController?
        let before = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let answer: @convention(block) (UIViewController) -> UIViewController? = { [weak self, weak root] controller in
            MainActor.assumeIsolated {
                if let self, self.isActive, controller === root { return self }
                return before(controller, selector)
            }
        }
        class_replaceMethod(type, selector, imp_implementationWithBlock(answer), method_getTypeEncoding(method))
    }

    func show(_ style: UIStatusBarStyle, isHidden: Bool) {
        guard !isActive || style != self.style || isHidden != isAway else { return }
        isActive = true
        self.style = style
        isAway = isHidden
        refresh()
    }

    func release() {
        guard isActive else { return }
        isActive = false
        refresh()
    }

    private func refresh() {
        UIView.animate(withDuration: 0.2) { self.root?.setNeedsStatusBarAppearanceUpdate() }
    }
}
