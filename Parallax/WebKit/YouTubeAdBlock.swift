import WebKit

/// Blocks ads on YouTube (and embedded youtube-nocookie players) without touching other sites.
///
/// Two layers, both installed on the shared `WKUserContentController`:
/// - A page-world script, injected at document start, strips ad payloads out of the player
///   config before the player reads them, hides leftover ad slots, and ends an ad that still
///   mounts. It has to run in the page world: the isolated world cannot see the page's
///   `JSON.parse` or `fetch`.
/// - A content-rule list that drops ad-network and ad-tracking requests issued from a YouTube
///   document. Video playback requests are left alone.
@MainActor
enum YouTubeAdBlock {
    static let ruleIdentifier = "parallax.youtube-ads"

    static let pageSource = """
    (function () {
      var host = (location.hostname || "").toLowerCase();
      var youtube = host === "youtu.be" || host === "youtube.com" || host.endsWith(".youtube.com")
        || host === "youtube-nocookie.com" || host.endsWith(".youtube-nocookie.com");
      if (!youtube || window.__parallaxYouTubeAds) return;
      window.__parallaxYouTubeAds = true;

      var fields = { adPlacements: 1, playerAds: 1, adSlots: 1 };
      var renderers = {
        adSlotRenderer: 1, adPlacementRenderer: 1, playerLegacyDesktopWatchAdsRenderer: 1,
        promotedSparklesWebRenderer: 1, promotedVideoRenderer: 1, compactPromotedVideoRenderer: 1,
        inFeedAdLayoutRenderer: 1, bannerPromoRenderer: 1
      };

      function isAdItem(item) {
        if (!item || typeof item !== "object" || Array.isArray(item)) return false;
        for (var key in item) if (renderers[key]) return true;
        return false;
      }

      function scrub(node, depth) {
        if (!node || typeof node !== "object" || depth > 24) return;
        if (Array.isArray(node)) {
          for (var i = node.length - 1; i >= 0; i--) {
            if (isAdItem(node[i])) node.splice(i, 1);
            else scrub(node[i], depth + 1);
          }
          return;
        }
        for (var key in node) {
          if (fields[key]) node[key] = [];
          else if (renderers[key]) delete node[key];
          else scrub(node[key], depth + 1);
        }
      }

      function worthScrubbing(text) {
        return typeof text === "string" && (
          text.indexOf("adPlacements") !== -1 || text.indexOf("playerAds") !== -1 ||
          text.indexOf("adSlotRenderer") !== -1 || text.indexOf("adSlots") !== -1
        );
      }

      var parse = JSON.parse;
      var wrappedParse = function (text, reviver) {
        var value = parse.call(this, text, reviver);
        if (worthScrubbing(text)) { try { scrub(value, 0); } catch (e) {} }
        return value;
      };
      try { Object.defineProperty(wrappedParse, "toString", { value: function () { return parse.toString(); } }); } catch (e) {}
      JSON.parse = wrappedParse;

      var readJSON = Response.prototype.json;
      var wrappedJSON = function () {
        return readJSON.apply(this, arguments).then(function (data) {
          try { scrub(data, 0); } catch (e) {}
          return data;
        });
      };
      try { Object.defineProperty(wrappedJSON, "toString", { value: function () { return readJSON.toString(); } }); } catch (e) {}
      Response.prototype.json = wrappedJSON;

      function adRequest(url) {
        return /doubleclick\\.net|googlesyndication\\.com|googleadservices\\.com|\\/api\\/stats\\/ads|\\/pagead\\/|\\/ptracking|get_midroll|ctier=L/i.test(String(url || ""));
      }
      function emptyAd() {
        return new Response("{}", { status: 200, headers: { "Content-Type": "application/json" } });
      }
      // Answer ad calls immediately. A blocked ad request that the player awaits
      // otherwise sits until the player's own timeout, and the watch page never starts.
      var nativeFetch = window.fetch;
      if (typeof nativeFetch === "function") {
        var wrappedFetch = function () {
          var url = "";
          try {
            var input = arguments[0];
            url = typeof input === "string" ? input : (input && input.url) || "";
          } catch (e) {}
          if (adRequest(url)) return Promise.resolve(emptyAd());
          return nativeFetch.apply(this, arguments);
        };
        try { Object.defineProperty(wrappedFetch, "toString", { value: function () { return nativeFetch.toString(); } }); } catch (e) {}
        try { window.fetch = wrappedFetch; } catch (e) {}
      }
      var xhrOpen = XMLHttpRequest.prototype.open;
      var xhrSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) {
        try { this.__pxAd = adRequest(url); } catch (e) { this.__pxAd = false; }
        return xhrOpen.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function () {
        if (!this.__pxAd) return xhrSend.apply(this, arguments);
        var xhr = this;
        setTimeout(function () {
          try {
            Object.defineProperty(xhr, "status", { configurable: true, get: function () { return 200; } });
            Object.defineProperty(xhr, "readyState", { configurable: true, get: function () { return 4; } });
            Object.defineProperty(xhr, "responseText", { configurable: true, get: function () { return "{}"; } });
            Object.defineProperty(xhr, "response", { configurable: true, get: function () { return "{}"; } });
          } catch (e) {}
          try { xhr.dispatchEvent(new Event("readystatechange")); } catch (e) {}
          try { xhr.dispatchEvent(new Event("load")); } catch (e) {}
          try { xhr.dispatchEvent(new Event("loadend")); } catch (e) {}
        }, 0);
      };

      function hook(name) {
        var current = window[name];
        try { scrub(current, 0); } catch (e) {}
        try {
          Object.defineProperty(window, name, {
            configurable: true,
            enumerable: true,
            get: function () { return current; },
            set: function (next) { try { scrub(next, 0); } catch (e) {} current = next; }
          });
        } catch (e) {}
      }
      hook("ytInitialPlayerResponse");
      hook("ytInitialData");

      function hideSlots() {
        if (document.getElementById("parallax-yt-ads")) return;
        var style = document.createElement("style");
        style.id = "parallax-yt-ads";
        style.textContent = ".video-ads,.ytp-ad-module,.ytp-ad-overlay-slot,ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-banner-promo-renderer,ytd-statement-banner-renderer,ytd-player-legacy-desktop-watch-ads-renderer{display:none!important}";
        (document.head || document.documentElement).appendChild(style);
      }
      if (document.documentElement) hideSlots();
      document.addEventListener("DOMContentLoaded", hideSlots);

      function tick() {
        var delay = 2000;
        if (document.visibilityState !== "hidden") {
          var player = document.querySelector(".html5-video-player.ad-showing");
          if (player) {
            delay = 500;
            var video = player.querySelector("video");
            if (video) {
              video.muted = true;
              if (isFinite(video.duration) && video.duration > 0) video.currentTime = video.duration;
            }
            var skip = player.querySelector(".ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button");
            if (skip) skip.click();
            var close = player.querySelector(".ytp-ad-overlay-close-button");
            if (close) close.click();
          }
        }
        setTimeout(tick, delay);
      }
      tick();
    })();
    """

    /// Safari content-blocker rules. `if-domain` keeps them from firing on any other site.
    static let rulesJSON = """
    [
      {"trigger":{"url-filter":"doubleclick\\\\.net","if-domain":["*youtube.com","*youtube-nocookie.com","youtu.be"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"googlesyndication\\\\.com","if-domain":["*youtube.com","*youtube-nocookie.com","youtu.be"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"googleadservices\\\\.com","if-domain":["*youtube.com","*youtube-nocookie.com","youtu.be"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"youtube\\\\.com/api/stats/ads","if-domain":["*youtube.com"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"youtube\\\\.com/pagead/","if-domain":["*youtube.com"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"youtube\\\\.com/ptracking","if-domain":["*youtube.com"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"youtube\\\\.com/get_midroll","if-domain":["*youtube.com"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"googlevideo\\\\.com/videoplayback.*ctier=L","if-domain":["*youtube.com","*youtube-nocookie.com"]},"action":{"type":"block"}}
    ]
    """

    /// Parsed only in YouTube frames. Other iframes never see this source.
    static let pageScript: WKUserScript = FilteredUserScript.make(
        source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page,
        include: [
            "*://*.youtube.com/*",
            "*://youtube.com/*",
            "*://*.youtube-nocookie.com/*",
            "*://youtube-nocookie.com/*",
            "*://youtu.be/*",
        ])

    static func isYouTubeHost(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "youtu.be" { return true }
        for domain in ["youtube.com", "youtube-nocookie.com"] {
            if host == domain || host.hasSuffix(".\(domain)") { return true }
        }
        return false
    }

    static func isYouTubePage(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host() else { return false }
        return isYouTubeHost(host)
    }

}
