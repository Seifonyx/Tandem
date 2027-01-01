//
//  AboveApps.swift
//  Tandem
//
//  What stands above the apps (UpdatesSection), in LiveContainer's grid since 4.3. It has its own place above the grid's content, as
//  a refresh control does. As a part of the grid's layout the page jumped: iOS keeps the apps still when that grows or goes, and
//  corrects the page once more a moment later (measured on the simulator, 1 January 2027).
//

import Combine
import SwiftUI
import UIKit

@MainActor
final class AboveApps {
    let host = UIHostingController(rootView: AboveAppsContent { _ in })
    private weak var collection: UICollectionView?
    private var showProblem: (String) -> Void = { _ in }
    private var height: CGFloat = 0
    private var changes: AnyCancellable?

    func attach(to collection: UICollectionView, showProblem: @escaping (String) -> Void) {
        self.collection = collection
        self.showProblem = showProblem
        host.view.backgroundColor = .clear
        // under the title bar it would move down inside its own place
        if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
        host.view.autoresizingMask = [.flexibleWidth]
        host.view.isHidden = true
        collection.addSubview(host.view)
        // they say so before they have changed
        changes = Publishers.MergeMany([
            UpdateManager.shared.objectWillChange.eraseToAnyPublisher(), RenewalStatus.shared.objectWillChange.eraseToAnyPublisher(),
            OwnInstallNotice.shared.objectWillChange.eraseToAnyPublisher(), BackupAuto.shared.objectWillChange.eraseToAnyPublisher(),
            DataManager.shared.model.objectWillChange.eraseToAnyPublisher(),
            NotificationCenter.default.publisher(for: UIContentSizeCategory.didChangeNotification).map { _ in }.eraseToAnyPublisher(),
        ])
        .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] _ in
            // after a turn of the main queue the new values are there
            DispatchQueue.main.async { self?.measure() }
        }
    }

    func measure() {
        guard let collection, collection.bounds.width > 0 else { return }
        // while nobody sees it SwiftUI may keep what it showed last
        host.rootView = AboveAppsContent { [weak self] in self?.showProblem($0) }
        let wanted = host.sizeThatFits(in: CGSize(width: collection.bounds.width, height: .greatestFiniteMagnitude)).height.rounded(.up)
        guard wanted.isFinite, wanted != height else { return }
        let more = wanted - height, place = collection.contentOffset.y, top = -collection.adjustedContentInset.top
        height = wanted
        host.view.isHidden = wanted == 0
        host.view.frame = CGRect(x: 0, y: -wanted, width: collection.bounds.width, height: wanted)
        collection.contentInset.top = wanted
        guard !collection.isTracking, !collection.isDecelerating else { return }
        // at the top what is new is in sight at once; someone who is down among the apps isn't moved
        collection.contentOffset.y = place < top + 40 ? top - more : max(place, top - more)
    }

    /// The grid's own taps would take them from its buttons.
    func contains(_ touch: UITouch) -> Bool {
        touch.view?.isDescendant(of: host.view) == true
    }
}

struct AboveAppsContent: View {
    let onProblem: (String) -> Void

    var body: some View {
        VStack(spacing: 0) { UpdatesSection(onProblem: onProblem) }.frame(maxWidth: .infinity)
    }
}
