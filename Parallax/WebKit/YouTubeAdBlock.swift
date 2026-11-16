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
        inFeedAdLayoutRenderer: 1, bannerPromoRenderer: 1,
        // The "Ad blockers are not allowed on YouTube" dialog arrives as data in the player and
        // watch-next responses. Dropping it keeps the dialog from ever being built.
        enforcementMessageViewModel: 1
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
          text.indexOf("adSlotRenderer") !== -1 || text.indexOf("adSlots") !== -1 ||
          text.indexOf("enforcementMessageViewModel") !== -1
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
        style.textContent = ".video-ads,.ytp-ad-module,.ytp-ad-overlay-slot,ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-banner-promo-renderer,ytd-statement-banner-renderer,ytd-player-legacy-desktop-watch-ads-renderer,ytd-enforcement-message-view-model,tp-yt-paper-dialog:has(ytd-enforcement-message-view-model),body:has(ytd-enforcement-message-view-model) tp-yt-iron-overlay-backdrop{display:none!important}";
        (document.head || document.documentElement).appendChild(style);
      }
      if (document.documentElement) hideSlots();
      document.addEventListener("DOMContentLoaded", hideSlots);

      // Fallback when the dialog still mounts (a response the scrub missed): take it down and
      // resume the video it paused.
      var enforcement = document.getElementsByTagName("ytd-enforcement-message-view-model");
      function dismissEnforcement() {
        var message = enforcement[0];
        if (!message) return false;
        var dialog = message.closest("tp-yt-paper-dialog") || message;
        try { dialog.remove(); } catch (e) {}
        var backdrops = document.querySelectorAll("tp-yt-iron-overlay-backdrop");
        for (var i = 0; i < backdrops.length; i++) {
          try { backdrops[i].classList.remove("opened"); backdrops[i].style.display = "none"; } catch (e) {}
        }
        var video = document.querySelector(".html5-video-player video");
        if (video && video.paused) { try { var p = video.play(); if (p && p.catch) p.catch(function () {}); } catch (e) {} }
        return true;
      }
      // A live collection, so the check on each mutation is a length read, not a DOM query.
      new MutationObserver(function () { if (enforcement.length) dismissEnforcement(); })
        .observe(document.documentElement || document, { childList: true, subtree: true });

      function tick() {
        var delay = 2000;
        dismissEnforcement();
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
    /// The three Google ad hosts are also in the tracker list. They are repeated here on purpose:
    /// the YouTube switch works even when tracker blocking is off.
    static let rulesJSON: String = {
        let everywhere = ["*youtube.com", "*youtube-nocookie.com", "youtu.be"]
        let youtube = ["*youtube.com"]
        let player = ["*youtube.com", "*youtube-nocookie.com"]
        return ContentRules.json([
            ContentRules.block(ContentRules.literal("doubleclick.net"), ifDomain: everywhere),
            ContentRules.block(ContentRules.literal("googlesyndication.com"), ifDomain: everywhere),
            ContentRules.block(ContentRules.literal("googleadservices.com"), ifDomain: everywhere),
            ContentRules.block(ContentRules.literal("youtube.com/api/stats/ads"), ifDomain: youtube),
            ContentRules.block(ContentRules.literal("youtube.com/pagead/"), ifDomain: youtube),
            ContentRules.block(ContentRules.literal("youtube.com/ptracking"), ifDomain: youtube),
            ContentRules.block(ContentRules.literal("youtube.com/get_midroll"), ifDomain: youtube),
            ContentRules.block(ContentRules.literal("googlevideo.com/videoplayback") + ".*ctier=L", ifDomain: player),
        ])
    }()

    /// A new script each call. Adding one `WKUserScript` instance twice crashes WebKit
    /// (`CFRetain` of null). The source returns immediately off YouTube.
    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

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
