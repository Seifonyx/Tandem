//
//  Eyes.swift
//  What only the page knows: whether a finger really tapped a link that can be seen, whether a tap got where it was meant to
//  go, and how its player is doing.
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

    private let world = WKContentWorld.world(name: "tandem")

    /// The page opened a window by itself, in a way Taps didn't see. If a tap was lost to it, it goes where it was meant to.
    func giveBackTap(in frame: WKFrameInfo, of web: WKWebView) {
        web.callAsyncJavaScript("globalThis.tandemGiveBack && tandemGiveBack()", in: frame, in: world)
    }

    func watch(_ configuration: WKWebViewConfiguration) {
        configuration.userContentController.add(self, contentWorld: world, name: "tandem")
        configuration.userContentController.addUserScript(
            WKUserScript(source: Self.script.replacingOccurrences(of: "PASSED", with: Taps.passed), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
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
    static let script = #"""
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

      // nothing can be seen of it, and it lies over at least a third of the page
      function isClear(part) {
        if (!part || part.nodeType !== 1 || part === document.body || part === document.documentElement) return false;
        var look = getComputedStyle(part), box = part.getBoundingClientRect();
        if (!/^(fixed|absolute)$/.test(look.position) || box.width * box.height < innerWidth * innerHeight / 3) return false;
        if (Number(look.opacity) < 0.05) return true;
        return /^(div|a|span|ins|section)$/.test(part.localName) && !part.shadowRoot && !part.children.length && !part.textContent.trim() &&
          look.backgroundImage === 'none' && /^(transparent|rgba\(.*, 0\))$/.test(look.backgroundColor);
      }
      // the highest place there is, right on the page: only an advertisement puts something there that can't be seen
      function letThrough(part) {
        if (!part || part.nodeType !== 1 || !(part.parentNode === document.documentElement || part.parentNode === document.body)) return;
        if (!(Number(getComputedStyle(part).zIndex) >= 2147483000) || getComputedStyle(part).pointerEvents === 'none' || !isClear(part)) return;
        part.style.setProperty('pointer-events', 'none', 'important');
        say('a clear sheet lets taps through');
      }
      function lookAt(parts) { parts.forEach(letThrough); }
      var sheets = new MutationObserver(function (changes) {
        changes.forEach(function (change) {
          var parts = Array.from(change.addedNodes);
          lookAt(parts);
          // some are only laid out a moment later
          if (parts.length) setTimeout(lookAt, 60, parts);
        });
      });
      function watchSheets() {
        sheets.observe(document.documentElement, { childList: true });
        if (document.body) sheets.observe(document.body, { childList: true });
      }
      if (document.documentElement) watchSheets();
      document.addEventListener('DOMContentLoaded', function () {
        watchSheets();
        lookAt(Array.from(document.body ? document.body.children : []));
      });

      // whether the last tap got to what was tapped. This hears of it first, so nobody can keep it from here
      var tap = null, clicks = 0;
      addEventListener('click', function (event) {
        if (!event.isTrusted) return;
        clicks += 1;
        var mine = tap = { part: event.composedPath()[0], x: event.clientX, y: event.clientY, came: false, at: Date.now() };
        mine.part.addEventListener('click', function () { mine.came = true; }, { capture: true, once: true });
      }, true);
      globalThis.tandemGiveBack = function () {
        // the window can come before the click does
        setTimeout(function () {
          var mine = tap;
          if (!mine || Date.now() - mine.at > 1500) return;
          var part = mine.part;
          if (isClear(part)) {
            part.style.setProperty('pointer-events', 'none', 'important');
            part = document.elementFromPoint(mine.x, mine.y);
          } else if (mine.came) return;
          tap = null;
          while (part && part.shadowRoot && part.shadowRoot.elementFromPoint(mine.x, mine.y) && part.shadowRoot.elementFromPoint(mine.x, mine.y) !== part)
            part = part.shadowRoot.elementFromPoint(mine.x, mine.y);
          if (!part || !part.isConnected) return;
          if (part.click) part.click(); else part.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, composed: true, view: window }));
          say('an advertisement took a tap, given back');
        }, 80);
      };
      addEventListener('PASSED', function () { say('an advertisement wanted a tap, the page got it'); }, true);

      // for the log: a finger on a button that came to nothing
      var finger = null, scrolled = 0;
      var quiet = { capture: true, passive: true }, button = 'a[href],button,input,select,label,summary,[role=button],[role=link],[role=tab],[role=menuitem],[onclick]';
      addEventListener('scroll', function () { scrolled = Date.now(); }, quiet);
      addEventListener('touchstart', function (event) {
        var touch = event.touches[0];
        var part = event.isTrusted && event.touches.length === 1 && Date.now() - scrolled > 150 &&
          event.composedPath().find(function (one) { return one.matches && one.matches(button); });
        finger = part ? { part: part, x: touch.clientX, y: touch.clientY, at: Date.now() } : null;
      }, quiet);
      addEventListener('touchmove', function (event) {
        var touch = event.touches[0];
        if (finger && Math.hypot(touch.clientX - finger.x, touch.clientY - finger.y) > 10) finger = null;
      }, quiet);
      addEventListener('touchcancel', function () { finger = null; }, quiet);
      addEventListener('touchend', function (event) {
        var mine = finger, before = clicks;
        finger = null;
        if (!mine || Date.now() - mine.at > 450) return;
        setTimeout(function () {
          if (clicks === before && !event.defaultPrevented && Date.now() - scrolled > 700)
            say('a tap on ' + mine.part.localName + (mine.part.isConnected ? '' : ' that is gone') + ' came to no click');
        }, 700);
      }, quiet);

      var left = 40, said = {};
      function say(line) {
        said[line] = (said[line] || 0) + 1;
        if (said[line] > 3 || left <= 0) return;
        left -= 1;
        tell({ say: line });
      }
      // how smooth a video is in full screen: the pictures the player had to leave out, every 10 seconds
      var film = null, reports = 0, seen = null;
      function look() {
        var now = film && film.isConnected && !film.paused && document.fullscreenElement && film.getVideoPlaybackQuality ? film.getVideoPlaybackQuality() : null;
        if (now && seen && reports < 60) {
          reports += 1;
          tell({ say: 'full screen video: ' + (now.totalVideoFrames - seen.total) + ' pictures in 10 s, ' + (now.droppedVideoFrames - seen.dropped) + ' left out' });
        }
        seen = now ? { total: now.totalVideoFrames, dropped: now.droppedVideoFrames } : null;
      }
      addEventListener('playing', function (event) {
        if (!event.target || event.target.localName !== 'video') return;
        if (!film) setInterval(look, 10000);
        film = event.target;
      }, true);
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
    """#
}
