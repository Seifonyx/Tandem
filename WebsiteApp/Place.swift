//
//  Place.swift
//  Where the person was in the website, kept on disk: iOS can end an app without a word.
//

import UIKit

struct Place {
    /// The website it belongs to. After the website was added again with another address it starts there.
    var start: String
    var page: String
    var scroll: Double
    /// WebKit's own record: the pages before this one, and what was typed into forms.
    var session: Data?
    var color: [Double]?
    /// Where the website's address forwards to, when that is another one.
    var home: String?

    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TandemWebsite", isDirectory: true)
    private static let file = folder.appendingPathComponent("place.plist")
    /// What the page looked like there. Shown while it loads again.
    private static let pictureFile = folder.appendingPathComponent("place.jpg")

    @MainActor static func picture() -> UIImage? {
        guard let data = try? Data(contentsOf: pictureFile), let picture = UIImage(data: data, scale: UIScreen.main.scale),
              // taken with the phone on its side it doesn't fit upright
              abs(picture.size.width - UIScreen.main.bounds.width) < 1 else { return nil }
        return picture
    }

    static func keep(_ picture: UIImage) {
        DispatchQueue.global(qos: .utility).async {
            guard let data = picture.jpegData(compressionQuality: 0.6) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: pictureFile, options: .atomic)
        }
    }

    static func load(start: URL) -> Place? {
        guard let data = try? Data(contentsOf: file),
              let stored = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              stored["start"] as? String == start.absoluteString, let page = stored["page"] as? String else { return nil }
        return Place(start: start.absoluteString, page: page, scroll: stored["scroll"] as? Double ?? 0,
                     session: stored["session"] as? Data, color: stored["color"] as? [Double], home: stored["home"] as? String)
    }

    func save() {
        var stored: [String: Any] = ["start": start, "page": page, "scroll": scroll]
        stored["session"] = session
        stored["color"] = color
        stored["home"] = home
        guard let data = try? PropertyListSerialization.data(fromPropertyList: stored, format: .binary, options: 0) else { return }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? data.write(to: Self.file, options: .atomic)
    }

    /// Lines for finding out later what happened, in the same folder. Names of sites only, no whole addresses.
    static func log(_ line: String) {
        let file = folder.appendingPathComponent("log.txt")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if text.utf8.count > 64 * 1024 { text = String(text.suffix(16 * 1024)) }
        text += "\(formatter.string(from: Date())) \(line)\n"
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }
}

extension UIColor {
    var parts: [Double]? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha), alpha > 0.5 else { return nil }
        return [red, green, blue].map { Double(min(max($0, 0), 1)) }
    }

    convenience init?(parts: [Double]?) {
        guard let parts, parts.count == 3 else { return nil }
        self.init(red: parts[0], green: parts[1], blue: parts[2], alpha: 1)
    }

    var isDark: Bool {
        guard let parts else { return false }
        return 0.299 * parts[0] + 0.587 * parts[1] + 0.114 * parts[2] < 0.55
    }
}
