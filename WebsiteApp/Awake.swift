//
//  Awake.swift
//  Coming back after Tandem was left. iOS throws away what a paused app had drawn, and WebKit draws it again when it hears that its
//  app is back. Inside Tandem it never hears that, so the page could stay black until something moved it (27 December 2026).
//

import UIKit
import WebKit

@MainActor
final class Awake {
    /// Tandem says these (StageManager), to every open website at once.
    static let left = "io.github.seifonyx.tandem.left", back = "io.github.seifonyx.tandem.back"

    var cover: () -> Void = {}
    var uncover: (String) -> Void = { _ in }
    private let web: WKWebView
    private let holder: UIView
    private var isLooking = false
    private var hasAnswered = false
    private var asked = 0
    private var leftAt: Date?
    private var lastBack = Date.distantPast
    #if targetEnvironment(simulator)
    /// Nothing is thrown away on the simulator, so a test asks for it.
    private let losesPage = ProcessInfo.processInfo.environment["TDWebsiteLosesPage"] != nil
    #endif

    init(_ web: WKWebView, in holder: UIView) {
        self.web = web
        self.holder = holder
    }

    /// Both come as NotificationCenter's, on the main thread.
    static func listen() {
        for name in [left, back] {
            CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
                guard let name = name?.rawValue as String? else { return }
                DispatchQueue.main.async { NotificationCenter.default.post(name: Notification.Name(name), object: nil) }
            }, name as CFString, nil, .deliverImmediately)
        }
    }

    func wentAway() {
        leftAt = Date()
        #if targetEnvironment(simulator)
        if losesPage { web.scrollView.isHidden = true }
        #endif
    }

    func cameBack() {
        // while a player fills the screen the page is in a window of WebKit's
        guard !isLooking, Date().timeIntervalSince(lastBack) > 2, web.superview === holder, holder.window != nil else { return }
        isLooking = true
        lastBack = Date()
        let away = leftAt.map { "after \(Int(Date().timeIntervalSince($0))) s away" } ?? "after a pause"
        Task {
            let how = await look()
            uncover("the page is there")
            Place.log("back \(away): \(how)")
            isLooking = false
        }
    }

    private func look() async -> String {
        let began = Date()
        var isCovered = false, isWoken = false
        hasAnswered = false
        asked += 1
        let asking = asked
        // two pictures of the page's own, so it runs and it draws
        web.callAsyncJavaScript("await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))", in: nil, in: .defaultClient) { [weak self] _ in
            // an answer to the last time counts for nothing
            if let self, self.asked == asking { self.hasAnswered = true }
        }
        if isBlank {
            isCovered = true
            cover()
        }
        while true {
            let waited = Date().timeIntervalSince(began)
            if hasAnswered && !isBlank || waited > 5 { break }
            // some pages are one colour
            if hasAnswered && isWoken && waited > 2 { break }
            if !isWoken, waited > (isCovered ? 0.3 : 1) {
                isWoken = true
                if !isCovered {
                    isCovered = true
                    cover()
                }
                await wake()
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        let time = String(format: "%.1f", Date().timeIntervalSince(began))
        let end = !hasAnswered ? "the page didn't answer in \(time) s" : isBlank ? "the page was still empty after \(time) s" : "the page was there after \(time) s"
        return end + (isCovered ? ", its last picture over it" : "") + (isWoken ? ", woken up" : "")
    }

    /// Out of its window and back in: WebKit draws a page that comes into one from the start. The page itself isn't loaded again.
    private func wake() async {
        guard web.superview === holder else { return }
        web.removeFromSuperview()
        try? await Task.sleep(nanoseconds: 50_000_000)
        #if targetEnvironment(simulator)
        web.scrollView.isHidden = false
        #endif
        web.frame = holder.bounds
        holder.insertSubview(web, at: 0)
    }

    /// Whether all that is on screen of the page is one colour. A small picture of what is drawn, not of what should be.
    private var isBlank: Bool {
        let wide = 48, high = 96
        guard web.window != nil, web.bounds.width > 0,
              let place = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        UIGraphicsPushContext(place)
        web.drawHierarchy(in: CGRect(x: 0, y: 0, width: wide, height: high), afterScreenUpdates: false)
        UIGraphicsPopContext()
        guard let data = place.data else { return false }
        let parts = data.bindMemory(to: UInt8.self, capacity: wide * high * 4)
        for spot in stride(from: 4, to: wide * high * 4, by: 4) {
            for part in 0..<4 where abs(Int(parts[spot + part]) - Int(parts[part])) > 4 { return false }
        }
        return true
    }
}
