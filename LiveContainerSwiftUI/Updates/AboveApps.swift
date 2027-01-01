//
//  AboveApps.swift
//  Tandem
//
//  What stands above the apps (UpdatesSection), in LiveContainer's grid since 4.3. The grid is told its height, so nothing depends on
//  how UIKit measures SwiftUI in it, and there is no empty place when there is nothing to say.
//

import Combine
import SwiftUI
import UIKit

@MainActor
final class AboveApps {
    static let kind = "td.above"

    let host = UIHostingController(rootView: AboveAppsContent { _ in })
    private weak var collection: UICollectionView?
    private weak var layout: UICollectionViewCompositionalLayout?
    private var showProblem: (String) -> Void = { _ in }
    private var height: CGFloat = 0
    private var changes: AnyCancellable?

    func attach(to collection: UICollectionView, _ layout: UICollectionViewCompositionalLayout, showProblem: @escaping (String) -> Void) {
        self.collection = collection
        self.layout = layout
        self.showProblem = showProblem
        host.view.backgroundColor = .clear
        // under the title bar it would move down inside its own place
        if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
        collection.register(AboveAppsView.self, forSupplementaryViewOfKind: Self.kind, withReuseIdentifier: Self.kind)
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
        guard let collection, let layout, collection.bounds.width > 0 else { return }
        // while nobody sees it SwiftUI may keep what it showed last
        host.rootView = AboveAppsContent { [weak self] in self?.showProblem($0) }
        let wanted = host.sizeThatFits(in: CGSize(width: collection.bounds.width, height: .greatestFiniteMagnitude)).height.rounded(.up)
        guard wanted.isFinite, wanted != height else { return }
        // the grid keeps the apps where they are, so what is new would be above the top of the screen. Someone who is down among the apps isn't moved
        let place = collection.contentOffset.y, isSeen = place < max(height, 1) - collection.adjustedContentInset.top
        height = wanted
        let configuration = layout.configuration
        configuration.boundarySupplementaryItems.removeAll { $0.elementKind == Self.kind }
        if wanted > 0 {
            configuration.boundarySupplementaryItems.append(NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(wanted)), elementKind: Self.kind, alignment: .top))
        }
        layout.configuration = configuration
        guard isSeen else { return }
        collection.layoutIfNeeded()
        stay(at: place)
        // the title bar may have changed its height with it
        DispatchQueue.main.async { [weak self] in self?.stay(at: place) }
    }

    private func stay(at place: CGFloat) {
        guard let collection, !collection.isTracking, !collection.isDecelerating, abs(collection.contentOffset.y - place) > 0.5 else { return }
        collection.contentOffset.y = place
        // the apps of this place, before anything is drawn
        collection.layoutIfNeeded()
    }

    func view(in collection: UICollectionView, at place: IndexPath) -> UICollectionReusableView {
        let view = collection.dequeueReusableSupplementaryView(ofKind: Self.kind, withReuseIdentifier: Self.kind, for: place)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        return view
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

private final class AboveAppsView: UICollectionReusableView {}
