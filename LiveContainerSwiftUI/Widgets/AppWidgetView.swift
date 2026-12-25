//
//  AppWidgetView.swift
//  Tandem
//
//  An app's settings for widgets: whether it may be in one, what it looks like, and the part of its screen to show.
//

import SwiftUI

@available(iOS 17.0, *)
struct AppWidgetView: View {
    let app: LCAppModel
    @State private var isIn: Bool
    @State private var screen: UIImage?
    @State private var isLooking = false
    @State private var isChoosing = false
    @State private var hasPiece = false
    @State private var problem = ""
    @State private var drawn = 0

    init(app: LCAppModel) {
        self.app = app
        _isIn = State(initialValue: !AppWidgets.isLeftOut(app))
    }

    private var folder: URL? { AppWidgets.folder(of: app) }

    var body: some View {
        Form {
            if AppWidgets.shared == nil {
                Text("td.widget.none".loc)
            } else if app.appInfo.isLocked || app.appInfo.isHidden {
                Text("td.widget.locked".loc)
            } else {
                Section {
                    Toggle("td.widget.show".loc, isOn: $isIn)
                        .onChange(of: isIn) { AppWidgets.leaveOut(app, !isIn) }
                } footer: {
                    Text("td.widget.about".loc)
                }
                if isIn {
                    Section { preview.id(drawn) } header: { Text("td.widget.preview".loc) }
                    Section {
                        Button(action: look) {
                            HStack {
                                Text("td.widget.piece".loc)
                                Spacer()
                                if isLooking { ProgressView() }
                            }
                        }
                        .disabled(isLooking)
                        if hasPiece {
                            Button("td.widget.piece.remove".loc, role: .destructive, action: remove)
                        }
                    } footer: {
                        Text(problem.isEmpty ? "td.widget.piece.about".loc : problem)
                            .foregroundStyle(problem.isEmpty ? Color.secondary : Color.red)
                    }
                }
            }
        }
        .navigationTitle("td.widget.title".loc)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refresh)
        .sheet(isPresented: $isChoosing, onDismiss: refresh) {
            if let screen { PieceChooser(screen: screen, done: keep) }
        }
    }

    private var preview: some View {
        let read = { (name: String) in folder.flatMap { UIImage(contentsOfFile: $0.appendingPathComponent(name).path) } }
        let piece = read(WidgetPlace.piece)
        let description = AppWidgets.describe(app)
        let feed = folder.flatMap { WidgetPlace.read(WidgetFeed.self, $0.appendingPathComponent(WidgetPlace.feed)) }
        // the cards that came with Tandem are in the widget itself
        let cards = Bundle.main.builtInPlugInsURL?.appendingPathComponent("TandemWidget.appex/\(description.bundleID).json")
        let card = folder.flatMap { WidgetPlace.read(WidgetCard.self, $0.appendingPathComponent(WidgetPlace.card)) }
            ?? cards.flatMap { WidgetPlace.read(WidgetCard.self, $0) }
        let face = WidgetRules.face(description, feed, card: card, content: .automatic, hasPiece: piece != nil, now: Date())
        let cover = read(WidgetPlace.cover)
        return WidgetFaceView(face: face, size: .medium, icon: app.appInfo.iconIsDarkIcon(false), cover: cover, piece: piece)
            .padding(16)
            .frame(height: 158)
            .background { WidgetBackdrop(face: face, cover: cover, piece: piece) }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }

    private func refresh() {
        hasPiece = folder.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent(WidgetPlace.part).path) } ?? false
        drawn += 1
    }

    /// Asks the open app for a picture of its screen as it is now.
    private func look() {
        guard let file = folder?.appendingPathComponent(WidgetPlace.screen) else { return }
        isLooking = true
        problem = ""
        Task { @MainActor in
            defer { isLooking = false }
            try? FileManager.default.removeItem(at: file)
            AppWidgets.tell(app.appInfo.relativeBundlePath, "screen")
            for _ in 0..<15 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if let data = try? Data(contentsOf: file), let image = UIImage(data: data) {
                    // the whole screen isn't kept: only the part that is chosen
                    try? FileManager.default.removeItem(at: file)
                    screen = image
                    isChoosing = true
                    return
                }
            }
            problem = String(format: "td.widget.piece.closed %@".loc, app.displayName)
        }
    }

    private func keep(_ part: CGRect) {
        guard let folder, let screen, let whole = screen.cgImage else { return }
        let size = CGSize(width: whole.width, height: whole.height)
        let area = CGRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height)
        guard let cut = whole.cropping(to: area.integral), let data = UIImage(cgImage: cut).jpegData(compressionQuality: 0.85) else { return }
        try? data.write(to: folder.appendingPathComponent(WidgetPlace.piece), options: .atomic)
        let place = ["x": part.minX, "y": part.minY, "width": part.width, "height": part.height].mapValues { Double($0) }
        try? JSONEncoder().encode(place).write(to: folder.appendingPathComponent(WidgetPlace.part), options: .atomic)
        AppWidgets.log("a part of \(app.displayName)'s screen was chosen")
        AppWidgets.redraw()
    }

    private func remove() {
        guard let folder else { return }
        for name in [WidgetPlace.part, WidgetPlace.piece] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        AppWidgets.redraw()
        refresh()
    }
}

/// A frame drawn with a finger over a picture of the app's screen.
@available(iOS 17.0, *)
private struct PieceChooser: View {
    let screen: UIImage
    let done: (CGRect) -> Void
    @Environment(\.dismiss) private var dismiss
    /// In fractions of the picture.
    @State private var part = CGRect(x: 0.05, y: 0.3, width: 0.9, height: 0.25)
    @State private var start: CGRect?

    var body: some View {
        NavigationStack {
            Color.clear
                .overlay {
                    Image(uiImage: screen).resizable().scaledToFit()
                        .overlay { GeometryReader { frame(in: $0.size) } }
                }
                .padding()
                .navigationTitle("td.widget.piece.choose".loc)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("lc.common.cancel".loc) { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("td.widget.piece.use".loc) {
                            done(part)
                            dismiss()
                        }
                    }
                }
        }
        .interactiveDismissDisabled()
    }

    private func frame(in size: CGSize) -> some View {
        let shown = CGRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height)
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(0.55)
                .mask {
                    Rectangle()
                        .overlay(alignment: .topLeading) {
                            Rectangle().frame(width: shown.width, height: shown.height).offset(x: shown.minX, y: shown.minY).blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .allowsHitTesting(false)
            Rectangle()
                .strokeBorder(.white, lineWidth: 2)
                .contentShape(Rectangle())
                .frame(width: shown.width, height: shown.height)
                .offset(x: shown.minX, y: shown.minY)
                .gesture(drag(size) { from, x, y in
                    CGRect(x: min(max(from.minX + x, 0), 1 - from.width), y: min(max(from.minY + y, 0), 1 - from.height), width: from.width, height: from.height)
                })
            Circle()
                .fill(.white)
                .frame(width: 24, height: 24)
                .padding(10)
                .contentShape(Rectangle())
                .offset(x: shown.maxX - 22, y: shown.maxY - 22)
                .gesture(drag(size) { from, x, y in
                    CGRect(x: from.minX, y: from.minY, width: min(max(from.width + x, 0.15), 1 - from.minX), height: min(max(from.height + y, 0.06), 1 - from.minY))
                })
                .accessibilityLabel("td.widget.piece.size".loc)
        }
    }

    private func drag(_ size: CGSize, _ change: @escaping (CGRect, CGFloat, CGFloat) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .onChanged { value in
                let from = start ?? part
                start = from
                part = change(from, value.translation.width / size.width, value.translation.height / size.height)
            }
            .onEnded { _ in start = nil }
    }
}
