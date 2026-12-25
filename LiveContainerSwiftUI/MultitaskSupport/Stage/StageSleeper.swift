//
//  StageSleeper.swift
//  Tandem
//

import UIKit

/// Stands where an app was that iOS closed: its icon and name, until it is open again. It is also what covers the app
/// while it starts, so nothing blank ever shows.
@available(iOS 16.0, *)
final class StageSleeper: UIView {
    var onTap: (() -> Void)?
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let hint = UILabel()

    init(name: String, icon: UIImage?) {
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        backgroundColor = UIColor(red: 0.07, green: 0.09, blue: 0.13, alpha: 1)
        layer.masksToBounds = true
        let image = UIImageView(image: icon)
        image.contentMode = .scaleAspectFill
        image.clipsToBounds = true
        image.layer.cornerRadius = 20
        image.layer.cornerCurve = .continuous
        let title = UILabel()
        title.text = name
        title.textColor = .white
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        hint.text = "td.stage.reopen".loc
        hint.textColor = UIColor(white: 1, alpha: 0.6)
        hint.font = .preferredFont(forTextStyle: .subheadline)
        let stack = UIStackView(arrangedSubviews: icon == nil ? [title, hint, spinner] : [image, title, hint, spinner])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 88),
            image.heightAnchor.constraint(equalToConstant: 88),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
        ])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        accessibilityIdentifier = "asleep \(name)"
        isOpening = false
    }

    required init?(coder: NSCoder) { fatalError() }

    var isOpening = false {
        didSet {
            hint.isHidden = isOpening
            if isOpening { spinner.startAnimating() } else { spinner.stopAnimating() }
        }
    }

    @objc private func tapped() { onTap?() }
}
