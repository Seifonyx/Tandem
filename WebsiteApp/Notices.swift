//
//  Notices.swift
//  The two things the app says itself: a line at the bottom, and that the website can't be reached.
//

import UIKit

/// A line with a button at the bottom. It goes by itself, or stays while the page is on another website.
final class Notice: UIVisualEffectView {
    private let label = UILabel()
    private let button = UIButton(type: .system)
    private var action: () -> Void = {}
    private(set) var isStaying = false
    private var isAboutPage = true
    private var isGoing = false
    private var hiding: DispatchWorkItem?
    /// The tests ask for longer: a busy Mac can need more than this to reach the button.
    private let seconds = ProcessInfo.processInfo.environment["TDWebsiteNotice"].flatMap(Double.init) ?? 6

    init() {
        super.init(effect: UIBlurEffect(style: .systemThickMaterialDark))
        overrideUserInterfaceStyle = .dark
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingMiddle
        button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        button.tintColor = UIColor(red: 0.55, green: 0.75, blue: 1, alpha: 1)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.addAction(UIAction { [weak self] _ in
            self?.hide()
            self?.action()
        }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [label, button])
        row.spacing = 14
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            row.topAnchor.constraint(equalTo: contentView.topAnchor),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            row.heightAnchor.constraint(equalToConstant: 44),
        ])
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// - isAboutPage: it goes when the page is at home again. A download has nothing to do with that.
    func show(_ text: String, button title: String, stays: Bool, isAboutPage: Bool = true, action: @escaping () -> Void) {
        self.isAboutPage = isAboutPage
        hiding?.cancel()
        label.text = text
        button.setTitle(title, for: .normal)
        self.action = action
        isStaying = stays
        appear()
        guard !stays else { return }
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hiding = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func endStaying() {
        if isStaying, isAboutPage { hide() }
    }

    private func hide() {
        hiding?.cancel()
        isStaying = false
        guard !isHidden, !isGoing else { return }
        isGoing = true
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 0
            self.transform = CGAffineTransform(translationX: 0, y: 14)
        } completion: { _ in
            // unless it was shown again meanwhile
            if self.isGoing { self.isHidden = true }
            self.isGoing = false
        }
    }

    private func appear() {
        if isHidden {
            alpha = 0
            transform = CGAffineTransform(translationX: 0, y: 14)
            isHidden = false
        }
        isGoing = false
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 1
            self.transform = .identity
        }
    }
}

final class Trouble: UIView {
    var onRetry: () -> Void = {}
    private let title = UILabel()
    private let about = UILabel()

    init() {
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        title.font = .preferredFont(forTextStyle: .title3)
        title.numberOfLines = 0
        title.textAlignment = .center
        about.font = .preferredFont(forTextStyle: .subheadline)
        about.textColor = .secondaryLabel
        about.numberOfLines = 0
        about.textAlignment = .center
        var look = UIButton.Configuration.filled()
        look.title = "Try again"
        look.cornerStyle = .capsule
        let button = UIButton(configuration: look, primaryAction: UIAction { [weak self] _ in self?.onRetry() })
        let stack = UIStackView(arrangedSubviews: [title, about, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -32),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String, about detail: String) {
        title.text = text
        about.text = detail
        about.isHidden = detail.isEmpty
        isHidden = false
    }
}
