import WebKit

/// Blocks ads on Rumble without touching its videos.
///
/// Rumble's player gets its ad plan from `embedJS/u3`: an `a.ads` list of pre-roll and mid-roll
/// slots (mid-rolls every nine minutes of watch time), each a waterfall of VAST tags on
/// `a.ads.rmbl.ws/video`, played through Google's IMA SDK. Live streams use `a.ls_midroll`.
/// The page script empties those before the player reads them. The rules block Rumble's ad
/// server (`ads.rmbl.ws`, which also serves the pause ads and the page's banner and sidebar ads)
/// on every site, and the IMA SDK on Rumble pages. Without IMA the player gives up on ads after
/// one second and plays the video (`hasima = 0`). Video files come from `rumble.com/hls-vod`,
/// `rumble.cloud` and `1a-1791.com`, which stay open.
@MainActor
enum RumbleAdBlock {
    static let ruleIdentifier = "parallax.rumble-ads"

    static let pageSource = #"""
    (function () {
      var host = "";
      try { host = (location.hostname || "").toLowerCase(); } catch (e) {}
      var global = typeof window === "undefined" ? this : window;
      if (!(host === "rumble.com" || host.endsWith(".rumble.com")) || global.__parallaxRumbleAds) return;
      var stats = { scrubbed: 0, slots: 0 };
      try { Object.defineProperty(global, "__parallaxRumbleAds", { value: stats }); } catch (e) { return; }

      function interesting(url) {
        return /\/embedJS\//i.test(String(url || ""));
      }

      // The player's video record: `a` holds the ad plan, `ua` or `u` the video files.
      function scrub(node, depth) {
        if (!node || typeof node !== "object" || depth > 6) return false;
        var changed = false;
        if (Array.isArray(node)) {
          for (var i = 0; i < node.length; i++) if (scrub(node[i], depth + 1)) changed = true;
          return changed;
        }
        var plan = node.a;
        if (plan && typeof plan === "object" && !Array.isArray(plan) && ("ua" in node || "u" in node || "aden" in plan)) {
          if (Array.isArray(plan.ads) && plan.ads.length) { stats.slots += plan.ads.length; plan.ads = []; changed = true; }
          if (plan.ls_midroll) { delete plan.ls_midroll; stats.slots += 1; changed = true; }
          if (changed) stats.scrubbed += 1;
          return changed;
        }
        for (var key in node) {
          if (!Object.prototype.hasOwnProperty.call(node, key)) continue;
          if (scrub(node[key], depth + 1)) changed = true;
        }
        return changed;
      }

      function worthScrubbing(text) {
        return typeof text === "string" && text.indexOf("\"aden\"") !== -1;
      }

      function spoof(fn, native) {
        try { Object.defineProperty(fn, "toString", { value: function () { return native.toString(); } }); } catch (e) {}
        return fn;
      }

      var parse = JSON.parse;
      JSON.parse = spoof(function (text, reviver) {
        var value = parse.call(this, text, reviver);
        if (worthScrubbing(text)) { try { scrub(value, 0); } catch (e) {} }
        return value;
      }, parse);

      // `response.json()` uses the built-in parser, so JSON.parse alone never sees it.
      var readJSON = Response.prototype.json;
      Response.prototype.json = spoof(function () {
        var url = "";
        try { url = this.url || ""; } catch (e) {}
        var pending = readJSON.apply(this, arguments);
        if (!interesting(url)) return pending;
        return pending.then(function (value) {
          try { scrub(value, 0); } catch (e) {}
          return value;
        });
      }, readJSON);

      var xhrOpen = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = spoof(function (method, url) {
        try { this.__pxRumbleUrl = String(url == null ? "" : url); } catch (e) {}
        return xhrOpen.apply(this, arguments);
      }, xhrOpen);
      var rawBody = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, "response");
      if (rawBody && rawBody.get) {
        Object.defineProperty(XMLHttpRequest.prototype, "response", {
          configurable: true,
          enumerable: !!rawBody.enumerable,
          get: function () {
            var body = rawBody.get.call(this);
            if (this.responseType === "json" && this.readyState === 4 && interesting(this.__pxRumbleUrl)) {
              try { scrub(body, 0); } catch (e) {}
            }
            return body;
          }
        });
      }
    })();
    """#

    /// Pages ads may sit on: Rumble itself and its embed player on other sites.
    private static let rumble = ["*rumble.com"]

    static let rulesJSON: String = {
        let adServer: ContentRules.Rule = [
            "trigger": ["url-filter": WebAdBlock.filter(for: "ads.rmbl.ws")],
            "action": ["type": "block"],
        ]
        let hidden = [
            "[id^=\"rac-ad-\"]",
            "[class^=\"js-rac-\"]",
            "[class*=\" js-rac-\"]",
            "iframe[src*=\"ads.rmbl.ws\"]",
        ]
        return ContentRules.json([
            adServer,
            ContentRules.block(WebAdBlock.filter(for: "imasdk.googleapis.com"), ifDomain: rumble),
            [
                "trigger": ["url-filter": ".*", "if-domain": rumble],
                "action": ["type": "css-display-none", "selector": hidden.joined(separator: ", ")],
            ],
        ])
    }()

    /// A new script each call. Adding one `WKUserScript` instance twice crashes WebKit.
    /// The source returns immediately off Rumble.
    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }

    static func isRumblePage(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host()?.lowercased() else { return false }
        return host == "rumble.com" || host.hasSuffix(".rumble.com")
    }
}
