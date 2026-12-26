//
//  Websites.swift
//  Tandem
//
//  Makes an app out of a website: its name and icon are looked up, and put into a copy of WebsiteApp (Website.zip,
//  made by ci/ci.sh). From there on it is installed, signed and opened like any other app.
//

import SwiftUI
import UIKit

struct Website {
    var url: URL
    var name: String
    var icon: UIImage
    var color: [Double]?
    /// Its own, not the letter drawn for a site without one.
    var hasIcon = false
}

enum Websites {
    static var template: URL? { Bundle.main.url(forResource: "Website", withExtension: "zip") }

    /// Throws when the site can't be reached. One that answers but doesn't show itself still gets a name and an icon.
    static func look(at url: URL) async throws -> Website {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        // the page made for iPhones, with the icons for them
        configuration.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.7 Mobile/15E148 Safari/604.1"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(from: url)
        let isAnswer = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
        let place = response.url ?? url
        let html = isAnswer ? String(decoding: data.prefix(1_000_000), as: UTF8.self) : ""
        let page = SiteRules.read(html, at: isAnswer ? place : url)

        var icons = page.icons
        if let manifest = page.manifest, let (data, _) = try? await session.data(from: manifest) {
            icons += SiteRules.icons(inManifest: data, at: manifest)
        }
        if let usual = URL(string: "/apple-touch-icon.png", relativeTo: place)?.absoluteURL { icons.append(usual) }
        for address in icons.prefix(6) {
            guard let (data, answer) = try? await session.data(from: address), (answer as? HTTPURLResponse)?.statusCode == 200,
                  let image = UIImage(data: data), image.size.width * image.scale >= 48 else { continue }
            return Website(url: url, name: page.name, icon: square(image, site: page.color), color: page.color, hasIcon: true)
        }
        return Website(url: url, name: page.name, icon: letter(page.name), color: page.color)
    }

    /// Turns the unpacked template into this website's app.
    static func fill(_ app: URL, with site: Website) throws {
        let file = app.appendingPathComponent("Info.plist")
        guard let info = NSMutableDictionary(contentsOf: file) else { throw "lc.appList.infoPlistCannotReadError".loc }
        info["CFBundleIdentifier"] = SiteRules.bundleID(for: site.url)
        info["CFBundleDisplayName"] = site.name
        info["CFBundleName"] = site.name
        info["TDWebsiteAddress"] = site.url.absoluteString
        if let color = site.color { info["TDWebsiteColor"] = color }
        info["CFBundleIcons"] = ["CFBundlePrimaryIcon": ["CFBundleIconFiles": ["AppIcon60x60"]]]
        try info.write(to: file)
        for scale in [2, 3] {
            guard let png = draw(site.icon, side: CGFloat(60 * scale)).pngData() else { continue }
            try png.write(to: app.appendingPathComponent("AppIcon60x60@\(scale)x.png"))
        }
    }

    // MARK: renewing

    static func isWebsite(_ app: LCAppModel) -> Bool { app.bundleIdentifier.hasPrefix(SiteRules.bundlePrefix) }

    /// An added website is a copy of the WebsiteApp of its day.
    static func isOld(_ app: LCAppModel) -> Bool {
        isWebsite(app) && template != nil && app.version != Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// The website as it was added, under the name it was given. The icon is looked up again.
    static func added(_ app: LCAppModel) async throws -> Website {
        let folder = URL(fileURLWithPath: app.appInfo.bundlePath()!)
        guard let info = NSDictionary(contentsOf: folder.appendingPathComponent("Info.plist")),
              let url = (info["TDWebsiteAddress"] as? String).flatMap(URL.init(string:)) else { throw "lc.appList.infoPlistCannotReadError".loc }
        let name = info["CFBundleDisplayName"] as? String ?? url.host ?? ""
        if var found = try? await look(at: url), found.hasIcon {
            found.name = name
            return found
        }
        let icon = UIImage(contentsOfFile: folder.appendingPathComponent("AppIcon60x60@3x.png").path)
        return Website(url: url, name: name, icon: icon ?? letter(name), color: info["TDWebsiteColor"] as? [Double])
    }

    // MARK: the icon

    private static func render(_ side: CGFloat, _ drawing: (CGRect) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let area = CGRect(x: 0, y: 0, width: side, height: side)
        return UIGraphicsImageRenderer(size: area.size, format: format).image { _ in drawing(area) }
    }

    private static func draw(_ image: UIImage, side: CGFloat) -> UIImage {
        render(side) { image.draw(in: $0) }
    }

    /// How bright the parts of a picture are that can be seen. Nil when nothing in it is see-through.
    private static func logoBrightness(_ image: UIImage) -> Double? {
        guard let picture = image.cgImage else { return nil }
        let side = 48
        var dots = [UInt8](repeating: 0, count: side * side * 4)
        let isDrawn = dots.withUnsafeMutableBytes { memory -> Bool in
            guard let context = CGContext(data: memory.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(picture, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard isDrawn else { return nil }
        var light = 0.0, seen = 0.0
        for dot in stride(from: 0, to: dots.count, by: 4) {
            // the colours are already multiplied by how solid the dot is
            light += SiteRules.brightness([Double(dots[dot]), Double(dots[dot + 1]), Double(dots[dot + 2])])
            seen += Double(dots[dot + 3])
        }
        guard seen > 0, seen < Double(side * side * 255) * 0.97 else { return nil }
        return light / seen
    }

    /// Icons may be see-through or not quite square; an app's icon can't be.
    private static func square(_ image: UIImage, site: [Double]?) -> UIImage {
        let behind = logoBrightness(image).map { SiteRules.backdrop(logo: $0, site: site) } ?? [1, 1, 1]
        return render(180) { area in
            UIColor(red: behind[0], green: behind[1], blue: behind[2], alpha: 1).setFill()
            UIRectFill(area)
            let scale = min(area.width / image.size.width, area.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height))
        }
    }

    /// For a site without an icon: its first letter.
    private static func letter(_ name: String) -> UIImage {
        render(180) { area in
            UIColor(red: 0.13, green: 0.17, blue: 0.25, alpha: 1).setFill()
            UIRectFill(area)
            let text = NSAttributedString(string: String(name.prefix(1)).uppercased(), attributes: [
                .font: UIFont.systemFont(ofSize: 96, weight: .semibold), .foregroundColor: UIColor.white,
            ])
            let size = text.size()
            text.draw(at: CGPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
        }
    }
}

/// Paste a link, see what it will be called and look like, add it.
struct AddWebsiteView: View {
    static let homeKey = "TDWebsiteToHomeScreen"
    let onAdd: (Website) -> Void
    @AppStorage(homeKey) private var toHomeScreen = true
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var site: Website?
    @State private var isLooking = false
    @State private var problem = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("td.website.address".loc, text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($isTyping)
                        .onSubmit(look)
                        .onChange(of: address) { _ in
                            site = nil
                            problem = ""
                        }
                } footer: {
                    Text(problem.isEmpty ? "td.website.about".loc : problem)
                        .foregroundStyle(problem.isEmpty ? Color.secondary : Color.red)
                }
                if site != nil {
                    Section {
                        HStack(spacing: 14) {
                            IconImageView(icon: site?.icon ?? UIImage())
                                .frame(width: 56, height: 56)
                                .accessibilityHidden(true)
                            TextField("td.website.name".loc, text: Binding(get: { site?.name ?? "" }, set: { site?.name = $0 }))
                                .font(.headline)
                        }
                        .padding(.vertical, 4)
                        Toggle("td.website.home".loc, isOn: $toHomeScreen)
                    } footer: {
                        Text("td.website.nameAbout".loc)
                    }
                }
            }
            .navigationTitle("td.website.add".loc)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("lc.common.cancel".loc) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isLooking {
                        ProgressView()
                    } else if site != nil {
                        Button("td.website.done".loc, action: add).disabled(name.isEmpty)
                    } else {
                        Button("td.website.find".loc, action: look).disabled(address.isEmpty)
                    }
                }
            }
            .task {
                // the sheet has to be up before the keyboard comes
                try? await Task.sleep(nanoseconds: 500_000_000)
                isTyping = true
            }
        }
        .navigationViewStyle(.stack)
    }

    private var name: String { (site?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    private func look() {
        guard !isLooking else { return }
        guard let url = SiteRules.address(address) else {
            problem = "td.website.notAnAddress".loc
            return
        }
        isTyping = false
        isLooking = true
        let asked = address
        Task { @MainActor in
            defer { isLooking = false }
            do {
                let found = try await Websites.look(at: url)
                // typed on in the meantime: that one isn't wanted any more
                if asked == address { site = found }
            } catch {
                if asked == address { problem = String(format: "td.website.notReached %@ %@".loc, url.host ?? "", error.localizedDescription) }
            }
        }
    }

    private func add() {
        guard var site else { return }
        site.name = name
        dismiss()
        onAdd(site)
    }
}
