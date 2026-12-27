//
//  App.swift
//  A website as an app of its own. Tandem makes a copy of this app for each website that is added, with the website's
//  name, icon and address in its Info.plist (LiveContainerSwiftUI/Websites), and runs it like any other app.
//

import UIKit

@main
final class SiteApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SiteScene.self
        return configuration
    }
}

@objc(TDSiteScene)
final class SiteScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var site: SiteController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        // the tests bring their own address
        let address = ProcessInfo.processInfo.environment["TDWebsiteAddress"] ?? info["TDWebsiteAddress"] as? String ?? ""
        let name = info["CFBundleDisplayName"] as? String ?? "Website"
        let site = SiteController(start: URL(string: address) ?? URL(string: "about:blank")!, name: name,
                                  color: UIColor(parts: info["TDWebsiteColor"] as? [Double]))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = site
        window.makeKeyAndVisible()
        self.window = window
        self.site = site
    }

    // inside Tandem none of these come, Tandem's own do (Awake.swift)
    func sceneWillResignActive(_ scene: UIScene) { site?.keepPlace(isLeaving: true) }
    func sceneDidEnterBackground(_ scene: UIScene) { site?.wentAway() }
    func sceneDidBecomeActive(_ scene: UIScene) { site?.cameBack(isSure: false) }
    func sceneDidDisconnect(_ scene: UIScene) { site?.keepPlace(isLeaving: true) }
}
