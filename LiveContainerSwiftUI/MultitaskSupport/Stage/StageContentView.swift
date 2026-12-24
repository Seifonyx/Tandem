//
//  StageContentView.swift
//  Tandem
//

import UIKit

/// Holds an app in full screen mode. An app reads its safe area from here, and UIKit works a view's safe area out from
/// where it is on the screen: a view sliding across would tell its app a new one each frame, and the app would lay
/// itself out again each time. Filling the screen is the only place this one ever rests, so it always says the screen's.
@objc(LCStageContentView) public final class StageContentView: UIView {
    public override var safeAreaInsets: UIEdgeInsets {
        window?.safeAreaInsets ?? super.safeAreaInsets
    }
}
