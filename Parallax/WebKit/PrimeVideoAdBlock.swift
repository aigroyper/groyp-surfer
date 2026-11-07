import WebKit

/// Blocks ads on Prime Video without touching the rest of Amazon.
///
/// Playback ads are entries in the `GetVodPlaybackResources` playlist (`type: "Remote"` slots that
/// resolve through `getVideoAds`). The page script drops those slots before the player builds the
/// timeline, and skips an ad that still mounts. `amazon-adsystem.com` is blocked only while the
/// top page is Prime Video, so shopping pages keep their own ads.
@MainActor
enum PrimeVideoAdBlock {
    static let ruleIdentifier = "parallax.primevideo-ads"

    static let pageSource = """
    (function () {
      var host = (location.hostname || "").toLowerCase();
      var path = (location.pathname || "").toLowerCase();
      var prime = host === "primevideo.com" || host.endsWith(".primevideo.com");
      if (!prime) {
        var labels = host.split(".");
        var amazon = labels.indexOf("amazon");
        prime = amazon >= 0 && amazon < labels.length - 1 &&
          (path.indexOf("/gp/video") !== -1 || path.indexOf("/amazon-video") !== -1 || path.indexOf("/primevideo") === 0);
      }
      if (!prime || window.__parallaxPrimeVideoAds) return;
      window.__parallaxPrimeVideoAds = true;

      function isAdSlot(item) {
        if (!item || typeof item !== "object") return false;
        if (item.type === "Ad") return true;
        if (item.type !== "Remote") return false;
        var urls = item.urlsInPriorityOrder;
        if (!Array.isArray(urls)) return true;
        for (var i = 0; i < urls.length; i++) {
          if (typeof urls[i] === "string" && /getVideoAds|getAds|adMarkerId|PAUSE_ADS/.test(urls[i])) return true;
        }
        return false;
      }

      function scrub(node, depth) {
        if (!node || typeof node !== "object" || depth > 30) return;
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) scrub(node[i], depth + 1);
          return;
        }
        if (Array.isArray(node.adBreaks)) node.adBreaks = [];
        if (Array.isArray(node.adBreakList)) node.adBreakList = [];
        if (Array.isArray(node.intraTitlePlaylist)) {
          node.intraTitlePlaylist = node.intraTitlePlaylist.filter(function (item) { return !isAdSlot(item); });
        }
        for (var key in node) {
          if (key === "adBreaks" || key === "adBreakList" || key === "intraTitlePlaylist") continue;
          scrub(node[key], depth + 1);
        }
      }

      function worthScrubbing(text) {
        return typeof text === "string" && (
          text.indexOf("intraTitlePlaylist") !== -1 || text.indexOf("adBreaks") !== -1 ||
          text.indexOf("adBreakList") !== -1 || text.indexOf("adMarkerId") !== -1
        );
      }

      var parse = JSON.parse;
      var wrappedParse = function (text, reviver) {
        var value = parse.call(this, text, reviver);
        if (worthScrubbing(text)) {
          try {
            if (Array.isArray(value) && text.indexOf("adMarkerId") !== -1 && text.indexOf("intraTitlePlaylist") === -1) {
              value.length = 0;
            } else {
              scrub(value, 0);
            }
          } catch (e) {}
        }
        return value;
      };
      try { Object.defineProperty(wrappedParse, "toString", { value: function () { return parse.toString(); } }); } catch (e) {}
      JSON.parse = wrappedParse;

      function parseClock(text) {
        var parts = String(text || "").trim().split(":");
        if (parts.length < 2 || parts.length > 3) return null;
        var seconds = 0;
        for (var i = 0; i < parts.length; i++) {
          var n = Number(parts[i]);
          if (!isFinite(n)) return null;
          seconds = seconds * 60 + n;
        }
        return seconds;
      }

      setInterval(function () {
        var timer = document.querySelector(".atvwebplayersdk-ad-timer-remaining-time, [class*='ad-timer-remaining']");
        if (!timer) return;
        var remaining = parseClock(timer.textContent);
        var root = timer.closest("[class*='atvwebplayersdk']") || document;
        var video = root.querySelector("video");
        if (video && remaining > 0 && remaining < 180 && isFinite(video.currentTime)) {
          var target = video.currentTime + remaining + 0.3;
          if (!isFinite(video.duration) || target < video.duration - 1) video.currentTime = target;
        }
        var skip = root.querySelector("[class*='ad-skip'], [class*='skip-button']");
        if (skip) skip.click();
      }, 500);
    })();
    """

    /// Display and pause-ad hosts only. The playback CDN stays open, and `getVideoAds` is left
    /// to the page script so the player gets an empty ad list instead of a failed request.
    static let rulesJSON = """
    [
      {"trigger":{"url-filter":"amazon-adsystem\\\\.com","if-domain":["*primevideo.com"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"PAUSE_ADS","if-domain":["*primevideo.com"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"amazon-adsystem\\\\.com","if-top-url":["^https://[^/]*amazon\\\\.[^/]+/gp/video","^https://[^/]*amazon\\\\.[^/]+/Amazon-Video","^https://[^/]*amazon\\\\.[^/]+/amazon-video","^https://[^/]*amazon\\\\.[^/]+/primevideo"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"PAUSE_ADS","if-top-url":["^https://[^/]*amazon\\\\.[^/]+/gp/video","^https://[^/]*amazon\\\\.[^/]+/Amazon-Video","^https://[^/]*amazon\\\\.[^/]+/amazon-video","^https://[^/]*amazon\\\\.[^/]+/primevideo"]},"action":{"type":"block"}}
    ]
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    static func isPrimeVideoPage(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased() else { return false }
        if host == "primevideo.com" || host.hasSuffix(".primevideo.com") { return true }
        let labels = host.split(separator: ".").map(String.init)
        guard let amazon = labels.firstIndex(of: "amazon"), amazon < labels.count - 1 else { return false }
        let path = url.path.lowercased()
        return path.contains("/gp/video") || path.contains("/amazon-video") || path.hasPrefix("/primevideo")
    }
}
