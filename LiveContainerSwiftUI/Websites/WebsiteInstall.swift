//
//  WebsiteInstall.swift
//  Tandem
//
//  Adding a website from the + above the apps, and putting an app on the Home Screen from its menu.
//

import SwiftUI
import UIKit

extension LCAppListViewController {
    func askForWebsite() {
        let page = AddWebsiteView { [weak self] site in Task { await self?.addWebsite(site) } }
        promptPresenter.present(UIHostingController(rootView: page), animated: true)
    }

    func putOnHomeScreen(_ app: LCAppModel) {
        navigationController?.pushViewController(UIHostingController(rootView: HomeScreenView(adding: app.appInfo.relativeBundlePath)), animated: true)
    }

    private func addWebsite(_ site: Website) async {
        guard !installing else { return }
        installing = true
        defer { installing = false }
        // its screen has to be gone before a question or a problem can show
        for _ in 0..<30 where promptPresenter.presentedViewController != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        do {
            guard let template = Websites.template else { throw "td.website.missing".loc }
            let before = sharedModel.apps
            try await installIpaFile(template) { try Websites.fill($0, with: site) }
            // none when the person called it off
            guard let new = sharedModel.apps.first(where: { app in app.bundleIdentifier == SiteRules.bundleID(for: site.url) && !before.contains { $0 === app } }) else { return }
            TandemLog.write("website: added \(SiteRules.bundleID(for: site.url))")
            guard UserDefaults.standard.object(forKey: AddWebsiteView.homeKey) as? Bool ?? true, promptPresenter.presentedViewController == nil else { return }
            putOnHomeScreen(new)
        } catch {
            TandemLog.write("website: not added: \(error.localizedDescription)")
            showError(error.localizedDescription)
        }
    }
}
