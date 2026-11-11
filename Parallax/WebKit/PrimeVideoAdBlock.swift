import WebKit

/// Blocks ads on Prime Video without touching the rest of Amazon.
///
/// Playback ads are `intraTitlePlaylist` entries other than `type: "Main"`, resolved through
/// `getVideoAds`, and sometimes DASH periods tagged `Ad`. The page script rewrites those
/// responses on `fetch`, `Response.json`, and XHR. `response.json()` uses the built-in parser,
/// so wrapping `JSON.parse` alone never sees them. A failed `getVideoAds` request can stall the
/// player, so the script answers it with an empty object. If an ad still mounts, the countdown
/// badge is skipped with the native `currentTime` setter.
/// `amazon-adsystem.com` is blocked only while the top page is Prime Video.
@MainActor
enum PrimeVideoAdBlock {
    static let ruleIdentifier = "parallax.primevideo-ads"

    static let pageSource = #"""
    (function () {
      var host = "";
      var path = "";
      try {
        host = (location.hostname || "").toLowerCase();
        path = (location.pathname || "").toLowerCase();
      } catch (e) {}
      var prime = host === "primevideo.com" || host.endsWith(".primevideo.com");
      if (!prime) {
        var labels = host.split(".");
        var amazon = labels.indexOf("amazon");
        prime = amazon >= 0 && amazon < labels.length - 1 &&
          (path.indexOf("/gp/video") !== -1 || path.indexOf("/amazon-video") !== -1 || path.indexOf("/primevideo") === 0);
      }
      var global = typeof window === "undefined" ? this : window;
      if (!prime || global.__parallaxPrimeVideoAds) return;
      global.__parallaxPrimeVideoAds = true;

      function interesting(url) {
        return /getVideoAds|GetPlaybackResources|GetVodPlaybackResources|GetLivePlaybackResources|\.mpd(\?|#|$)/i.test(String(url || ""));
      }

      function scrub(node, depth) {
        if (!node || typeof node !== "object" || depth > 30) return false;
        var changed = false;
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) if (scrub(node[i], depth + 1)) changed = true;
          return changed;
        }
        if (Array.isArray(node.adBreaks) && node.adBreaks.length) { node.adBreaks = []; changed = true; }
        if (Array.isArray(node.adBreakList) && node.adBreakList.length) { node.adBreakList = []; changed = true; }
        if (Array.isArray(node.cuepoints) && node.cuepoints.length) { node.cuepoints = []; changed = true; }
        if (Array.isArray(node.cuepointPlaylist) && node.cuepointPlaylist.length) { node.cuepointPlaylist = []; changed = true; }
        if (Object.prototype.hasOwnProperty.call(node, "pauseBehavior")) { delete node.pauseBehavior; changed = true; }
        if (Object.prototype.hasOwnProperty.call(node, "pauseAdsResolution")) { delete node.pauseAdsResolution; changed = true; }
        if (Array.isArray(node.intraTitlePlaylist)) {
          var kept = [];
          var dropped = false;
          for (var p = 0; p < node.intraTitlePlaylist.length; p++) {
            var item = node.intraTitlePlaylist[p];
            if (item && typeof item === "object" && item.type === "Main") kept.push(item);
            else dropped = true;
          }
          if (dropped) { node.intraTitlePlaylist = kept; changed = true; }
        }
        if (Array.isArray(node.playlist)) {
          var creatives = [];
          var creative = false;
          for (var a = 0; a < node.playlist.length; a++) {
            var entry = node.playlist[a];
            var desc = entry && (entry.description || entry);
            var kind = desc && (desc.contentType || entry.type);
            if (kind === "Ad" || kind === "Remote") creative = true;
            else creatives.push(entry);
          }
          if (creative) { node.playlist = creatives; changed = true; }
        }
        for (var key in node) {
          if (!Object.prototype.hasOwnProperty.call(node, key)) continue;
          if (key === "adBreaks" || key === "adBreakList" || key === "intraTitlePlaylist" || key === "playlist" || key === "cuepoints" || key === "cuepointPlaylist") continue;
          if (scrub(node[key], depth + 1)) changed = true;
        }
        return changed;
      }

      function parseDuration(dur) {
        if (!dur) return null;
        var h = /([\d.]+)H/.exec(dur);
        var m = /([\d.]+)M/.exec(dur);
        var s = /([\d.]+)S/.exec(dur);
        if (!h && !m && !s) return null;
        return (h ? parseFloat(h[1]) * 3600 : 0) + (m ? parseFloat(m[1]) * 60 : 0) + (s ? parseFloat(s[1]) : 0);
      }

      function formatDuration(total) {
        var hours = Math.floor(total / 3600);
        var minutes = Math.floor((total % 3600) / 60);
        var seconds = total % 60;
        var parts = [];
        if (hours > 0) parts.push(hours + "H");
        if (minutes > 0) parts.push(minutes + "M");
        parts.push(seconds.toFixed(3) + "S");
        return "PT" + parts.join("");
      }

      function stripMpd(text) {
        if (!text || text.indexOf("Period") === -1 || text.indexOf("Ad") === -1) return null;
        var dom;
        try { dom = new DOMParser().parseFromString(text, "text/xml"); } catch (e) { return null; }
        if (!dom || dom.getElementsByTagName("parsererror").length) return null;
        var periods = dom.getElementsByTagNameNS("*", "Period");
        var list = [];
        for (var i = 0; i < periods.length; i++) list.push(periods[i]);
        var adPeriods = [];
        for (var j = 0; j < list.length; j++) {
          var props = list[j].getElementsByTagNameNS("*", "SupplementalProperty");
          for (var k = 0; k < props.length; k++) {
            var value = props[k].getAttribute("value");
            if (value === "Ad" || value === "FadeAd") { adPeriods.push(list[j]); break; }
          }
        }
        if (!adPeriods.length || adPeriods.length === list.length) return null;
        for (var r = 0; r < adPeriods.length; r++) {
          if (adPeriods[r].parentNode) adPeriods[r].parentNode.removeChild(adPeriods[r]);
        }
        var left = dom.getElementsByTagNameNS("*", "Period");
        var durations = [];
        for (var n = 0; n < left.length; n++) {
          var parsed = parseDuration(left[n].getAttribute("duration"));
          if (parsed == null) { durations = null; break; }
          durations.push(parsed);
        }
        if (durations) {
          var sum = 0;
          for (var t = 0; t < left.length; t++) {
            if (t === 0) left[t].removeAttribute("start");
            else left[t].setAttribute("start", formatDuration(sum));
            sum += durations[t];
          }
        }
        try { return new XMLSerializer().serializeToString(dom); } catch (e) { return null; }
      }

      // Resolves with `fallback` when `promise` does not settle in time, so an ad
      // decision the player is awaiting cannot hold playback.
      function budget(promise, ms, fallback) {
        return new Promise(function (resolve) {
          var done = false;
          var timer = setTimeout(function () {
            if (done) return;
            done = true;
            resolve(fallback);
          }, ms);
          Promise.resolve(promise).then(function (value) {
            if (done) return;
            done = true;
            clearTimeout(timer);
            resolve(value);
          }, function () {
            if (done) return;
            done = true;
            clearTimeout(timer);
            resolve(fallback);
          });
        });
      }
      function emptyAds() {
        return new Response("{}", { status: 200, headers: { "Content-Type": "application/json" } });
      }

      function rewrite(url, text) {
        if (typeof text !== "string" || !text) return null;
        var address = String(url || "");
        if (/getVideoAds/i.test(address)) return "{}";
        if (/\.mpd(\?|#|$)/i.test(address) || text.indexOf("<MPD") !== -1 || text.indexOf(":MPD") !== -1) return stripMpd(text);
        var trimmed = text.trim();
        if (trimmed.charAt(0) !== "{" && trimmed.charAt(0) !== "[") return null;
        if (trimmed.indexOf("intraTitlePlaylist") === -1 && trimmed.indexOf("adBreaks") === -1 &&
            trimmed.indexOf("cuepoints") === -1 && trimmed.indexOf("adMarkerId") === -1 &&
            trimmed.indexOf("pauseAdsResolution") === -1) return null;
        var value;
        try { value = parse(trimmed); } catch (e) { return null; }
        if (!scrub(value, 0)) return null;
        try { return JSON.stringify(value); } catch (e) { return null; }
      }

      var parse = JSON.parse;
      function worthScrubbing(text) {
        return typeof text === "string" && (
          text.indexOf("intraTitlePlaylist") !== -1 || text.indexOf("adBreaks") !== -1 ||
          text.indexOf("adMarkerId") !== -1 || text.indexOf("cuepoints") !== -1 ||
          text.indexOf("pauseAdsResolution") !== -1
        );
      }
      var wrappedParse = function (text, reviver) {
        var value = parse.call(this, text, reviver);
        if (worthScrubbing(text)) { try { scrub(value, 0); } catch (e) {} }
        return value;
      };
      try { Object.defineProperty(wrappedParse, "toString", { value: function () { return parse.toString(); } }); } catch (e) {}
      JSON.parse = wrappedParse;

      function spoof(fn, native) {
        try { Object.defineProperty(fn, "toString", { value: function () { return native.toString(); } }); } catch (e) {}
        return fn;
      }

      function copyResponse(response, body) {
        var headers = new Headers(response.headers);
        headers.delete("content-encoding");
        headers.delete("content-length");
        return new Response(body, { status: response.status, statusText: response.statusText, headers: headers });
      }

      var readJSON = Response.prototype.json;
      Response.prototype.json = spoof(function () {
        var response = this;
        var url = "";
        try { url = response.url || ""; } catch (e) {}
        if (!interesting(url)) return readJSON.apply(response, arguments);
        var ads = /getVideoAds/i.test(url);
        return budget(response.clone().text(), 1500, null).then(function (text) {
          if (text == null) return ads ? {} : readJSON.apply(response, arguments);
          var next = rewrite(url, text);
          return parse(next == null ? text : next);
        });
      }, readJSON);

      var nativeFetch = global.fetch;
      if (typeof nativeFetch === "function") {
        var wrappedFetch = spoof(function () {
          var requested = "";
          try {
            var input = arguments[0];
            requested = typeof input === "string" ? input : (input && input.url) || "";
          } catch (e) {}
          var ads = /getVideoAds/i.test(requested);
          var pending = nativeFetch.apply(this, arguments);
          if (!ads && !interesting(requested)) return pending;
          return budget(pending, ads ? 1200 : 4000, null).then(function (response) {
            if (!response) {
              if (ads) return emptyAds();
              return Promise.reject(new TypeError("Load failed"));
            }
            var url = requested;
            try { if (response.url) url = response.url; } catch (e) {}
            if (!interesting(url)) return response;
            return budget(response.clone().text(), 1500, null).then(function (text) {
              if (text == null) return ads ? copyResponse(response, "{}") : response;
              var next = rewrite(url, text);
              if (next == null) return response;
              return copyResponse(response, next);
            });
          });
        }, nativeFetch);
        try { global.fetch = wrappedFetch; } catch (e) {}
      }

      var xhrOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (method, url) {
        try { this.__pxUrl = String(url == null ? "" : url); } catch (e) { this.__pxUrl = ""; }
        return xhrOpen.apply(this, arguments);
      };
      var rawText = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, "responseText");
      var rawBody = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, "response");
      if (rawText && rawText.get) {
        Object.defineProperty(XMLHttpRequest.prototype, "responseText", {
          configurable: true,
          enumerable: !!rawText.enumerable,
          get: function () {
            var raw = rawText.get.call(this);
            if (!interesting(this.__pxUrl) || this.readyState !== 4) return raw;
            if (this.__pxText != null) return this.__pxText;
            var next = rewrite(this.__pxUrl, raw);
            this.__pxText = next == null ? raw : next;
            return this.__pxText;
          }
        });
      }
      if (rawBody && rawBody.get) {
        Object.defineProperty(XMLHttpRequest.prototype, "response", {
          configurable: true,
          enumerable: !!rawBody.enumerable,
          get: function () {
            var type = this.responseType;
            if (type && type !== "text" && type !== "json") return rawBody.get.call(this);
            if (!interesting(this.__pxUrl) || this.readyState !== 4) return rawBody.get.call(this);
            if (type === "json") {
              var body = rawBody.get.call(this);
              try { scrub(body, 0); } catch (e) {}
              if (/getVideoAds/i.test(String(this.__pxUrl || ""))) return {};
              return body;
            }
            try { return this.responseText; } catch (e) { return rawBody.get.call(this); }
          }
        });
      }

      var timeDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "currentTime");
      var readTime = timeDesc && timeDesc.get;
      var writeTime = timeDesc && timeDesc.set;

      function clock(text) {
        var match = String(text || "").match(/(?:(\d{1,2}):)?(\d{1,2}):(\d{2})/);
        if (!match) return null;
        var hours = match[1] ? Number(match[1]) : 0;
        var minutes = Number(match[2]);
        var seconds = Number(match[3]);
        if (!isFinite(hours) || !isFinite(minutes) || !isFinite(seconds)) return null;
        return hours * 3600 + minutes * 60 + seconds;
      }

      function findAdClock() {
        var nodes = document.querySelectorAll(
          ".atvwebplayersdk-ad-timer-remaining-time, .atvwebplayersdk-adtimeindicator-text, [class*='ad-timer'], [class*='adtimeindicator']"
        );
        var i, text, secs;
        for (i = 0; i < nodes.length; i++) {
          text = (nodes[i].textContent || "").replace(/\s+/g, " ").trim();
          secs = clock(text);
          if (secs > 0 && secs < 180) return { node: nodes[i], seconds: secs };
        }
        var video = document.querySelector(".atvwebplayersdk-video-surface video, video");
        if (!video || !video.closest) return null;
        var root = video.closest("[class*='dv-player'], [class*='atvwebplayersdk-player']") || video.parentElement;
        if (!root) return null;
        var walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
        var seen = 0;
        while (walker.nextNode()) {
          if (++seen > 4000) break;
          var el = walker.currentNode;
          if (el.childElementCount > 4) continue;
          text = (el.textContent || "").replace(/\s+/g, " ").trim();
          if (text.length > 16 || !/^ad\s+\d{1,2}:\d{2}(?::\d{2})?$/i.test(text)) continue;
          secs = clock(text);
          if (secs > 0 && secs < 180) return { node: el, seconds: secs };
        }
        return null;
      }

      function findVideo(node) {
        var current = node;
        while (current && current !== document.body) {
          var videos = current.querySelectorAll ? current.querySelectorAll("video") : [];
          var fallback = null;
          for (var i = 0; i < videos.length; i++) {
            var candidate = videos[i];
            if (!(candidate.currentSrc || candidate.src)) continue;
            fallback = candidate;
            var time = readTime ? readTime.call(candidate) : candidate.currentTime;
            if (!candidate.paused && time > 0) return candidate;
          }
          if (fallback) return fallback;
          current = current.parentElement;
        }
        var surfaces = document.querySelectorAll(".atvwebplayersdk-video-surface video");
        for (var s = surfaces.length - 1; s >= 0; s--) {
          if (surfaces[s].currentSrc || surfaces[s].src) return surfaces[s];
        }
        return null;
      }

      function seekPast(video, remaining) {
        var now = readTime ? readTime.call(video) : video.currentTime;
        if (!isFinite(now)) return;
        var duration = video.duration;
        var target = now + remaining + 0.25;
        var timeLeft = isFinite(duration) ? duration - now : Infinity;
        if (isFinite(duration) && duration > 0 && duration < 240 && remaining + 1 >= timeLeft) target = Math.max(now, duration - 0.05);
        else if (isFinite(duration) && target > duration - 0.05) target = duration - 0.05;
        if (!(target > now + 0.2)) return;
        try {
          if (writeTime) writeTime.call(video, target);
          else video.currentTime = target;
        } catch (e) {}
      }

      var boosted = null;
      var savedRate = 1;
      var savedMuted = false;
      var pending = null;
      function restore() {
        if (!boosted) return;
        try { boosted.playbackRate = savedRate; boosted.muted = savedMuted; } catch (e) {}
        boosted = null;
      }

      function tick() {
        var delay = 2000;
        if (document.visibilityState !== "hidden") {
          var ad = null;
          try { ad = findAdClock(); } catch (e) {}
          if (!ad) {
            pending = null;
            restore();
          } else {
            delay = 300;
            var root = ad.node.closest ? (ad.node.closest("[class*='atvwebplayersdk']") || document) : document;
            var skip = root.querySelector && root.querySelector("[class*='ad-skip'], [class*='skip-button'], [class*='skippable']");
            if (skip) skip.click();
            var video = findVideo(ad.node);
            if (video) {
              var now = readTime ? readTime.call(video) : video.currentTime;
              if (pending && pending.video === video && !(now > pending.before + 0.5)) {
                if (boosted !== video) {
                  savedRate = video.playbackRate || 1;
                  savedMuted = !!video.muted;
                  boosted = video;
                }
                try { video.muted = true; video.playbackRate = 16; } catch (e) {}
              } else if (pending && now > pending.before + 0.5) {
                restore();
              }
              seekPast(video, ad.seconds);
              pending = { video: video, before: now };
            }
          }
        }
        setTimeout(tick, delay);
      }
      tick();
    })();
    """#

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

    /// Parsed only on Prime Video and Amazon video pages. Shopping pages and other sites skip it.
    static let pageScript: WKUserScript = FilteredUserScript.make(
        source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page,
        include: [
            "*://*.primevideo.com/*",
            "*://primevideo.com/*",
            "*://*.amazon.*/gp/video*",
            "*://*.amazon.*/Amazon-Video*",
            "*://*.amazon.*/amazon-video*",
            "*://*.amazon.*/primevideo*",
        ])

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
