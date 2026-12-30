//
//  Downloads.swift
//  Files a website hands out. They come into this app first, and into Files when the person says so: nothing a page starts by itself
//  is ever kept.
//

import UIKit
import WebKit

@MainActor
final class Downloads: NSObject, WKDownloadDelegate, UIDocumentPickerDelegate {
    private static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TandemDownloads", isDirectory: true)

    private final class Item {
        let download: WKDownload
        var file: URL?
        var watch: NSKeyValueObservation?
        var shown = Date.distantPast
        init(_ download: WKDownload) { self.download = download }
    }

    /// A line at the bottom, with a button.
    var say: (_ text: String, _ button: String, _ stays: Bool, _ action: @escaping () -> Void) -> Void = { _, _, _, _ in }
    var present: (UIViewController) -> Void = { _ in }
    private var items: [Item] = []
    /// Until it is saved, or the website is opened again.
    private(set) var ready: [URL] = []
    private var saving: URL?

    override init() {
        super.init()
        try? FileManager.default.removeItem(at: Self.folder)
    }

    func take(_ download: WKDownload) {
        download.delegate = self
        items.append(Item(download))
    }

    private func item(_ download: WKDownload) -> Item? { items.first { $0.download === download } }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping @MainActor (URL?) -> Void) {
        guard let item = item(download) else { return completionHandler(nil) }
        // a folder for each: two files can have the same name, and WebKit writes over none
        let folder = Self.folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(SiteRules.fileName(suggestedFilename))
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) } catch { return completionHandler(nil) }
        item.file = file
        let name = file.lastPathComponent, total = response.expectedContentLength
        let show = { [weak self] (done: Int64) in
            let size = { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            self?.say(total > 0 ? "\(Int(Double(done) / Double(total) * 100))% of \(size(total)) · \(name)" : done > 0 ? "\(size(done)) · \(name)" : "Downloading \(name)", "Cancel", true) { [weak self] in
                self?.cancel(download)
            }
        }
        show(0)
        item.watch = download.progress.observe(\.completedUnitCount) { progress, _ in
            let done = progress.completedUnitCount
            DispatchQueue.main.async { [weak self] in
                guard let item = self?.item(download), Date().timeIntervalSince(item.shown) > 0.5 else { return }
                item.shown = Date()
                show(done)
            }
        }
        Place.log("a download begins, \(total > 0 ? "\(total / 1024) KB" : "size unknown")")
        completionHandler(file)
    }

    private func cancel(_ download: WKDownload) {
        remove(download)
        download.cancel { _ in }
        Place.log("a download was cancelled")
    }

    private func remove(_ download: WKDownload) {
        item(download)?.watch?.invalidate()
        items.removeAll { $0.download === download }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = item(download)?.file else { return }
        remove(download)
        // one that isn't saved now can be saved from the options
        ready.append(file)
        Place.log("a download is there")
        say("\(file.lastPathComponent) is ready", "Save", false) { [weak self] in self?.save(file) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let name = item(download).map({ $0.file?.lastPathComponent ?? "The file" }) else { return }
        remove(download)
        Place.log("a download failed: \((error as NSError).domain) \((error as NSError).code)")
        say("\(name) couldn’t be downloaded", "OK", false) {}
    }

    /// Asks where it goes, in iOS's own window.
    func save(_ file: URL) {
        saving = file
        let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        present(picker)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let saving else { return }
        ready.removeAll { $0 == saving }
        try? FileManager.default.removeItem(at: saving.deletingLastPathComponent())
        self.saving = nil
        Place.log("a download was saved")
    }
}
