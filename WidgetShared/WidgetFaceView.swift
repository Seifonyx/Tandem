//
//  WidgetFaceView.swift
//  Tandem
//
//  Draws a WidgetFace. Used by the widget itself, by the preview in an app's settings, and by ci/harness.
//

import SwiftUI

@available(iOS 17.0, *)
struct WidgetFaceView: View {
    enum Size { case small, medium, large, line, round }

    let face: WidgetFace
    let size: Size
    var icon: UIImage?
    var cover: UIImage?
    var piece: UIImage?
    /// Makes the button around a label. Only the widget can make ones that work.
    var button: (WidgetFace.Button, AnyView) -> AnyView = { $1 }

    var body: some View {
        switch size {
        case .round: round
        case .line: line
        default:
            if face.picture == .piece, piece != nil { pieceLabel } else if size == .small { small } else { wide }
        }
    }

    // MARK: Home Screen

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                mark(face.picture == .cover ? 56 : 40)
                Spacer(minLength: 4)
                if face.picture == .cover { iconView(20) } else { badge }
            }
            Spacer(minLength: 6)
            words(lines: 2)
            if !face.controls.isEmpty {
                controls(34).padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var wide: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 14) {
                mark(face.picture == .cover ? (size == .large ? 120 : 84) : 48)
                VStack(alignment: .leading, spacing: 6) {
                    words(lines: size == .large ? 3 : 2)
                    if let progress = face.progress {
                        ProgressView(timerInterval: progress, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
                            .tint(.white)
                    }
                }
                Spacer(minLength: 0)
                if face.picture == .cover { iconView(22).frame(maxHeight: .infinity, alignment: .top) } else { badge }
            }
            if !face.controls.isEmpty { controls(size == .large ? 48 : 36) }
            if !shownButtons.isEmpty { rows }
            if size == .large { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    /// A part of the app's screen fills the widget (WidgetBackdrop). Here is only whose it is.
    private var pieceLabel: some View {
        HStack(spacing: 6) {
            iconView(18)
            if size != .small { Text(face.title).font(.caption.weight(.semibold)).lineLimit(1) }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 6)
        .background(.black.opacity(0.55), in: Capsule())
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(face.title)
    }

    private var shownButtons: [WidgetFace.Button] {
        Array(face.buttons.prefix(size == .large ? 6 : face.controls.isEmpty ? 2 : 0))
    }

    private var rows: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(Array(shownButtons.enumerated()), id: \.offset) { _, item in
                button(item, AnyView(
                    Label(item.title, systemImage: item.symbol)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .padding(.horizontal, 8)
                        .background(.white.opacity(0.14), in: Capsule())
                ))
            }
        }
        .foregroundStyle(.white)
    }

    private func controls(_ side: CGFloat) -> some View {
        HStack(spacing: size == .small ? 6 : 14) {
            ForEach(Array(face.controls.enumerated()), id: \.offset) { _, item in
                button(item, AnyView(
                    Image(systemName: item.symbol)
                        .font(.system(size: side * 0.42, weight: .semibold))
                        .frame(width: side, height: side)
                        .background(.white.opacity(0.16), in: Circle())
                        .accessibilityLabel(item.title)
                ))
            }
            if size != .small { Spacer(minLength: 0) }
        }
        .foregroundStyle(.white)
    }

    private func words(lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let note = face.note { Text(note).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
            Text(face.title).font(size == .small ? .subheadline.weight(.semibold) : .headline).lineLimit(face.controls.isEmpty || size == .large ? lines : 1)
            if let text = face.text {
                Text(text).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(face.controls.isEmpty || size == .large ? lines : 1)
            }
        }
        .foregroundStyle(.white)
    }

    /// The cover, the card's own symbol, or the app's icon.
    @ViewBuilder private func mark(_ side: CGFloat) -> some View {
        if face.picture == .cover, let cover {
            Image(uiImage: cover).resizable().scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.14, style: .continuous))
                .accessibilityHidden(true)
        } else {
            iconView(side)
        }
    }

    @ViewBuilder private func iconView(_ side: CGFloat) -> some View {
        if let icon {
            Image(uiImage: icon).resizable().scaledToFit()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Image(systemName: face.symbol ?? "app").font(.system(size: side * 0.6)).frame(width: side, height: side).accessibilityHidden(true)
        }
    }

    @ViewBuilder private var badge: some View {
        if face.badge > 0 {
            Text(face.badge > 99 ? "99+" : "\(face.badge)")
                .font(.caption2.bold())
                .padding(.horizontal, 7)
                .frame(minHeight: 20)
                .background(.red, in: Capsule())
                .foregroundStyle(.white)
                .accessibilityLabel("\(face.badge) unread")
        }
    }

    // MARK: Lock Screen

    private var line: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                if let symbol = face.symbol { Image(systemName: symbol) }
                Text(face.title).lineLimit(1)
            }
            .font(.headline)
            if let text = face.text { Text(text).font(.body).lineLimit(1) }
            if let progress = face.progress {
                ProgressView(timerInterval: progress, countsDown: false, label: { EmptyView() }, currentValueLabel: { EmptyView() })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var round: some View {
        ZStack {
            Circle().fill(.white.opacity(0.15))
            if face.badge > 0 {
                Text(face.badge > 99 ? "99+" : "\(face.badge)").font(.title3.bold())
            } else if let symbol = face.symbol ?? (face.progress != nil ? "waveform" : nil) {
                Image(systemName: symbol).font(.title3.weight(.semibold))
            } else {
                Text(String(face.title.prefix(1))).font(.title2.bold())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(face.title)
    }
}

/// Behind the face: the chosen part of the app's screen, the cover out of focus, or Tandem's dark navy.
@available(iOS 17.0, *)
struct WidgetBackdrop: View {
    let face: WidgetFace
    var cover: UIImage?
    var piece: UIImage?

    /// A picture that is cut off still takes the taps of what lies around it.
    var body: some View { backdrop.allowsHitTesting(false) }

    @ViewBuilder private var backdrop: some View {
        if face.picture == .piece, let piece {
            Color.black.overlay { Image(uiImage: piece).resizable().scaledToFill() }.clipped()
        } else {
            LinearGradient(colors: [colour(1), colour(0.5)], startPoint: .top, endPoint: .bottom)
                .overlay {
                    if face.picture == .cover, let cover {
                        Image(uiImage: cover).resizable().scaledToFill().blur(radius: 30).opacity(0.45)
                        Color.black.opacity(0.35)
                    }
                }
                .clipped()
        }
    }

    private var shade: (red: Double, green: Double, blue: Double) {
        guard let hex = face.color, hex.count == 7, hex.hasPrefix("#"), let value = Int(hex.dropFirst(), radix: 16) else { return (0.15, 0.18, 0.24) }
        return (Double(value >> 16) / 255, Double(value >> 8 & 255) / 255, Double(value & 255) / 255)
    }

    private func colour(_ strength: Double) -> Color {
        Color(red: shade.red * strength, green: shade.green * strength, blue: shade.blue * strength)
    }
}
