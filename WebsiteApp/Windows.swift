//
//  Windows.swift
//  Windows a page opens by itself. Nearly all of them are advertisements, a few are for signing in.
//

import UIKit
import WebKit

/// A window nobody sees yet. The page has it, so it goes on as if it had opened: one that is refused is tried again at
/// the next tap, and the tap is lost. Where it wants to go decides what becomes of it.
@MainActor
final class QuietWindow: NSObject, WKNavigationDelegate {
    enum Fate { case shown, closed }
    let web: WKWebView
    private let decide: (URL, QuietWindow) -> Fate
    private var isShown = false

    init(_ configuration: WKWebViewConfiguration, decide: @escaping (URL, QuietWindow) -> Fate) {
        web = WKWebView(frame: .zero, configuration: configuration)
        self.decide = decide
        super.init()
        web.navigationDelegate = self
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard !isShown, let url = action.request.url, url.scheme != "about" else { return decisionHandler(.allow) }
        isShown = decide(url, self) == .shown
        decisionHandler(isShown ? .allow : .cancel)
    }
}

/// Signing in with another account: a window the page itself closes when it is done.
final class SignInWindow: UIViewController, WKUIDelegate {
    private let window: QuietWindow

    init(_ window: QuietWindow) {
        self.window = window
        super.init(nibName: nil, bundle: nil)
        window.web.uiDelegate = self
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = window.web }

    func webViewDidClose(_ webView: WKWebView) { dismiss(animated: true) }
}
