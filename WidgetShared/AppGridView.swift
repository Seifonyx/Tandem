//
//  AppGridView.swift
//  Tandem
//
//  Every app in Tandem with its icon, like a piece of the Home Screen that fills itself. Used by the widget and by ci/harness.
//

import SwiftUI

@available(iOS 17.0, *)
struct AppGridView: View {
    struct Item: Identifiable {
        var id: String
        var name: String
        var icon: UIImage?
        var link: URL
    }

    let items: [Item]
    let rows: Int
    static let columns = 4

    /// Rows that are filled one after the other, and stay where they are when there are few apps.
    private var lines: [[Item?]] {
        (0..<rows).map { row in
            (0..<Self.columns).map { column in
                let index = row * Self.columns + column
                return index < items.count ? items[index] : nil
            }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 8) {
                    ForEach(Array(line.enumerated()), id: \.offset) { _, item in
                        Group {
                            if let item { Link(destination: item.link) { label(item) } } else { Color.clear }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    private func label(_ item: Item) -> some View {
        VStack(spacing: 3) {
            Group {
                if let icon = item.icon {
                    Image(uiImage: icon).resizable().scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.secondary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            Text(item.name).font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
    }
}
