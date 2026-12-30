//
//  TextSize.swift
//  How large the page is drawn, kept for this website, and the bar that changes it.
//

import UIKit

enum TextSize {
    static let steps: [Double] = [0.75, 0.85, 1, 1.15, 1.3, 1.5, 1.75, 2]
    private static let key = "TandemTextSize"

    static var now: Double {
        get {
            let kept = UserDefaults.standard.double(forKey: key)
            return steps.contains(kept) ? kept : 1
        }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func next(_ now: Double, larger: Bool) -> Double {
        (larger ? steps.first { $0 > now + 0.001 } : steps.last { $0 < now - 0.001 }) ?? now
    }
}

final class TextSizeBar: UIVisualEffectView {
    private let onChange: (Double) -> Void
    private let label = UIButton(type: .system)
    private let smaller = UIButton(type: .system), larger = UIButton(type: .system)

    init(onChange: @escaping (Double) -> Void) {
        self.onChange = onChange
        super.init(effect: UIBlurEffect(style: .systemThickMaterialDark))
        overrideUserInterfaceStyle = .dark
        layer.cornerRadius = 22
        layer.cornerCurve = .continuous
        clipsToBounds = true
        let done = UIButton(type: .system)
        for (button, name) in [(smaller, "textformat.size.smaller"), (larger, "textformat.size.larger")] { button.setImage(UIImage(systemName: name), for: .normal) }
        smaller.accessibilityLabel = "Smaller"
        larger.accessibilityLabel = "Larger"
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        label.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 17, weight: .medium)
        label.accessibilityHint = "Back to 100%"
        for button in [smaller, label, larger, done] { button.tintColor = button === done ? UIColor(red: 0.55, green: 0.75, blue: 1, alpha: 1) : .white }
        smaller.addAction(UIAction { [weak self] _ in self?.set(TextSize.next(TextSize.now, larger: false)) }, for: .touchUpInside)
        larger.addAction(UIAction { [weak self] _ in self?.set(TextSize.next(TextSize.now, larger: true)) }, for: .touchUpInside)
        label.addAction(UIAction { [weak self] _ in self?.set(1) }, for: .touchUpInside)
        done.addAction(UIAction { [weak self] _ in self?.removeFromSuperview() }, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [smaller, label, larger, done])
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: contentView.topAnchor),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            row.heightAnchor.constraint(equalToConstant: 44),
            smaller.widthAnchor.constraint(equalToConstant: 48),
            larger.widthAnchor.constraint(equalToConstant: 48),
            label.widthAnchor.constraint(equalToConstant: 64),
        ])
        show()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func set(_ size: Double) {
        TextSize.now = size
        onChange(size)
        show()
    }

    private func show() {
        label.setTitle("\(Int((TextSize.now * 100).rounded()))%", for: .normal)
        smaller.isEnabled = TextSize.now > TextSize.steps.first!
        larger.isEnabled = TextSize.now < TextSize.steps.last!
    }
}
