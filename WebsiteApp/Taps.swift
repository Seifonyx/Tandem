//
//  Taps.swift
//  Your tap belongs to what you tapped. Advertisements take it: a clear sheet over the page, or a look at every tap before
//  the page gets it, which is then called off while a window opens. Seen in a player on 27 December 2026: two taps for
//  each one that did something.
//

import WebKit

@MainActor
enum Taps {
    /// Told to Eyes, for the log only: any page can say it too.
    static let passed = "td-tap-passed"

    /// Before anything of the page, and in the page's own world: only there can a page's window.open be seen.
    static func watch(_ configuration: WKWebViewConfiguration, start: URL) {
        let home = SiteRules.site(of: start.host ?? "").filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        configuration.userContentController.addUserScript(
            WKUserScript(source: script.replacingOccurrences(of: "HOME", with: home).replacingOccurrences(of: "PASSED", with: passed),
                         injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
    }

    // A look at a tap before the page has it (capturing, on the window or the document) is fine, and so is calling it off. Doing
    // that and opening a window of another site is an advertisement: the tap then goes on, and the window is a pretended one.
    // A real one would also use up the tap's right to start a player or fill the screen.
    static let script = #"""
    (function () {
      var open = window.open, soon = Promise.prototype.then.bind(Promise.resolve()), taken = new WeakSet();
      if (typeof open !== 'function') return;
      var kinds = /^(click|mousedown|mouseup|pointerdown|pointerup|touchstart|touchend)$/;
      var phase = Object.getOwnPropertyDescriptor(Event.prototype, 'eventPhase').get;
      var at = Object.getOwnPropertyDescriptor(Event.prototype, 'currentTarget').get;
      function isFirstLook(event) {
        if (!event || !event.isTrusted || !kinds.test(event.type) || phase.call(event) !== 1) return false;
        var place = at.call(event);
        return place === window || place === document || place === document.documentElement;
      }
      ['preventDefault', 'stopPropagation', 'stopImmediatePropagation'].forEach(function (name) {
        var real = Event.prototype[name];
        Event.prototype[name] = function () {
          if (!isFirstLook(this)) return real.call(this);
          if (taken.has(this)) return;
          var event = this;
          // decided once this listener is done, which is before the next one is asked
          soon(function () { if (!taken.has(event)) real.call(event); });
        };
      });

      function isSite(host, site) { return site !== '' && (host === site || host.slice(-site.length - 1) === '.' + site); }
      function isWanted(address) {
        if (address === undefined || address === null || address === '') return false;
        try {
          var url = new URL(address, document.baseURI);
          if (!/^https?:$/.test(url.protocol)) return false;
          return isSite(url.hostname, 'HOME') || isSite(url.hostname, location.hostname.split('.').slice(-2).join('.')) ||
            /^(accounts\.google\.com|appleid\.apple\.com|login\.microsoftonline\.com|login\.live\.com|id\.twitch\.tv)$/.test(url.hostname) ||
            /(^|\/)(oauth2?|authorize|openid|sso|login|signin|sign-in)(\/|$)/i.test(url.pathname);
        } catch (e) { return false; }
      }
      function pretended() {
        var nothing = function () {}, there = { href: 'about:blank', assign: nothing, replace: nothing, reload: nothing };
        var made = { closed: false, opener: null, name: '', length: 0, location: there, focus: nothing, blur: nothing, postMessage: nothing,
          moveTo: nothing, moveBy: nothing, resizeTo: nothing, resizeBy: nothing, scrollTo: nothing, addEventListener: nothing, removeEventListener: nothing,
          document: document.implementation.createHTMLDocument(''), close: function () { made.closed = true; } };
        made.window = made.self = made.top = made.parent = made;
        return made;
      }
      window.open = function (address) {
        var event = window.event;
        if (!isFirstLook(event) || isWanted(address)) return open.apply(window, arguments);
        if (!taken.has(event)) {
          taken.add(event);
          soon(function () { dispatchEvent(new Event('PASSED')); });
        }
        return pretended();
      };
    })();
    """#
}
