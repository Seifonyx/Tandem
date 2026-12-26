//
//  Eyes.swift
//  Two things only the page knows: whether a finger really tapped a link that can be seen, and how its player is doing.
//  It runs in a world of its own, so the website neither sees it nor can speak in its name.
//

import WebKit

@MainActor
final class Eyes: NSObject, WKScriptMessageHandler {
    private var tapped: (host: String, at: Date)?

    /// Whether this address is the link that was just tapped.
    func sawTap(on url: URL) -> Bool {
        guard let tapped, Date().timeIntervalSince(tapped.at) < 2 else { return false }
        return tapped.host == (url.host ?? url.scheme ?? "").lowercased()
    }

    func watch(_ configuration: WKWebViewConfiguration) {
        let world = WKContentWorld.world(name: "tandem")
        configuration.userContentController.add(self, contentWorld: world, name: "tandem")
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let said = message.body as? [String: String] else { return }
        if let link = said["link"], let url = URL(string: link) {
            tapped = ((url.host ?? url.scheme ?? "").lowercased(), Date())
        } else if let line = said["say"] {
            Place.log("\(message.frameInfo.isMainFrame ? "page" : "frame"): \(line.prefix(200))")
        }
    }

    // A clear sheet over the whole page that is a link is an advertisement, and so is a click no finger made.
    private static let script = """
    (function () {
      function tell(what) { try { webkit.messageHandlers.tandem.postMessage(what); } catch (e) {} }
      addEventListener('click', function (event) {
        if (!event.isTrusted) return;
        var link = event.composedPath().find(function (part) { return part.localName === 'a' && part.href; });
        if (!link) return;
        var box = link.getBoundingClientRect();
        var isLarge = box.width * box.height > innerWidth * innerHeight * 0.3;
        var isEmpty = !link.textContent.trim() && !link.querySelector('img,svg,picture,video,canvas');
        if ((isLarge && isEmpty) || Number(getComputedStyle(link).opacity) < 0.1) return;
        tell({ link: String(link.href.baseVal || link.href) });
      }, true);

      var left = 30, said = {};
      function say(line) {
        said[line] = (said[line] || 0) + 1;
        if (said[line] > 3 || left <= 0) return;
        left -= 1;
        tell({ say: line });
      }
      ['play', 'playing', 'waiting', 'stalled', 'error', 'ended'].forEach(function (name) {
        document.addEventListener(name, function (event) {
          var player = event.target;
          if (!player || !/^(video|audio)$/.test(player.localName || '')) return;
          var problem = name === 'error' && player.error ? ' ' + player.error.code + ' ' + (player.error.message || '') : '';
          say(player.localName + ' ' + name + problem + ', ready ' + player.readyState + (player.muted ? ', muted' : ''));
        }, true);
      });
      ['fullscreenchange', 'webkitfullscreenchange'].forEach(function (name) {
        document.addEventListener(name, function () { say(document.fullscreenElement ? 'full screen' : 'not full screen'); });
      });
      ['fullscreenerror', 'webkitfullscreenerror'].forEach(function (name) {
        document.addEventListener(name, function () { say('full screen refused'); });
      });
      addEventListener('error', function (event) { if (event.message) say('script: ' + event.message); });
    })();
    """
}
