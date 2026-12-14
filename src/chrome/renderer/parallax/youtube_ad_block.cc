// Copyright 2026 The Parallax Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "chrome/renderer/parallax/youtube_ad_block.h"

#include <string_view>

#include "base/strings/string_util.h"
#include "content/public/renderer/render_frame.h"
#include "net/base/net_errors.h"
#include "net/url_request/redirect_info.h"
#include "services/network/public/cpp/resource_request.h"
#include "third_party/blink/public/common/loader/url_loader_throttle.h"
#include "third_party/blink/public/platform/web_string.h"
#include "third_party/blink/public/platform/web_url.h"
#include "third_party/blink/public/web/web_document.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "third_party/blink/public/web/web_script_source.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace parallax {

namespace {

// Ported from the WebKit app's YouTubeAdBlock.swift. It must run in the page
// (main) world: an isolated world can't see the page's JSON.parse or fetch.
constexpr char kPageScript[] = R"JS((function () {
  var host = (location.hostname || "").toLowerCase();
  var youtube = host === "youtu.be" || host === "youtube.com" || host.endsWith(".youtube.com")
    || host === "youtube-nocookie.com" || host.endsWith(".youtube-nocookie.com");
  if (!youtube || window.__parallaxYouTubeAds) return;
  try {
    Object.defineProperty(window, "__parallaxYouTubeAds", { value: true });
  } catch (e) { return; }

  var fields = { adPlacements: 1, playerAds: 1, adSlots: 1 };
  var renderers = {
    adSlotRenderer: 1, adPlacementRenderer: 1, playerLegacyDesktopWatchAdsRenderer: 1,
    promotedSparklesWebRenderer: 1, promotedVideoRenderer: 1, compactPromotedVideoRenderer: 1,
    inFeedAdLayoutRenderer: 1, bannerPromoRenderer: 1,
    // The "Ad blockers are not allowed on YouTube" dialog arrives as data in the
    // player and watch-next responses. Dropping it keeps it from being built.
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

  // Wrapped natives report the original source, so a page check of
  // fn.toString() still sees "[native code]".
  function disguise(wrapper, original) {
    try {
      Object.defineProperty(wrapper, "toString", {
        value: function () { return Function.prototype.toString.call(original); }
      });
    } catch (e) {}
    return wrapper;
  }

  var parse = JSON.parse;
  JSON.parse = disguise(function (text, reviver) {
    var value = parse.call(this, text, reviver);
    if (worthScrubbing(text)) { try { scrub(value, 0); } catch (e) {} }
    return value;
  }, parse);

  var readJSON = Response.prototype.json;
  Response.prototype.json = disguise(function () {
    return readJSON.apply(this, arguments).then(function (data) {
      try { scrub(data, 0); } catch (e) {}
      return data;
    });
  }, readJSON);

  function adRequest(url) {
    return /doubleclick\.net|googlesyndication\.com|googleadservices\.com|\/api\/stats\/ads|\/pagead\/|\/ptracking|get_midroll|ctier=L/i.test(String(url || ""));
  }
  function emptyAd() {
    return new Response("{}", { status: 200, headers: { "Content-Type": "application/json" } });
  }
  // Answer ad calls at once. The browser cancels them anyway, and a cancelled
  // request that the player awaits stalls the watch page until its timeout.
  var nativeFetch = window.fetch;
  if (typeof nativeFetch === "function") {
    window.fetch = disguise(function () {
      var url = "";
      try {
        var input = arguments[0];
        url = typeof input === "string" ? input : (input && input.url) || "";
      } catch (e) {}
      if (adRequest(url)) return Promise.resolve(emptyAd());
      return nativeFetch.apply(this, arguments);
    }, nativeFetch);
  }
  var xhrOpen = XMLHttpRequest.prototype.open;
  var xhrSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = disguise(function (method, url) {
    try { this.__pxAd = adRequest(url); } catch (e) { this.__pxAd = false; }
    return xhrOpen.apply(this, arguments);
  }, xhrOpen);
  XMLHttpRequest.prototype.send = disguise(function () {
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
  }, xhrSend);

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
    style.textContent = ".video-ads,.ytp-ad-module,.ytp-ad-overlay-slot,#player-ads,#masthead-ad,"
      + "ytd-ad-slot-renderer,ytd-in-feed-ad-layout-renderer,ytd-banner-promo-renderer,"
      + "ytd-statement-banner-renderer,ytd-player-legacy-desktop-watch-ads-renderer,"
      + "ytd-promoted-sparkles-web-renderer,ytd-promoted-video-renderer,"
      + "ytd-rich-item-renderer:has(> #content > ytd-ad-slot-renderer),"
      + "ytd-enforcement-message-view-model,"
      + "tp-yt-paper-dialog:has(ytd-enforcement-message-view-model),"
      + "body:has(ytd-enforcement-message-view-model) tp-yt-iron-overlay-backdrop"
      + "{display:none!important}";
    (document.head || document.documentElement).appendChild(style);
  }
  if (document.documentElement) hideSlots();
  document.addEventListener("DOMContentLoaded", hideSlots);

  // Fallback when the dialog still mounts (a response the scrub missed): take
  // it down and resume the video it paused.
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
  // A live collection, so each mutation costs a length read, not a query.
  new MutationObserver(function () { if (enforcement.length) dismissEnforcement(); })
    .observe(document.documentElement || document, { childList: true, subtree: true });

  // Last resort for an ad that still plays: mute it, jump to its end, and
  // press Skip.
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
})();)JS";

bool HostIs(std::string_view host, std::string_view domain) {
  if (host == domain) {
    return true;
  }
  return host.size() > domain.size() &&
         base::EndsWith(host, domain) &&
         host[host.size() - domain.size() - 1] == '.';
}

bool IsYouTubeHost(std::string_view host) {
  return host == "youtu.be" || HostIs(host, "youtube.com") ||
         HostIs(host, "youtube-nocookie.com");
}

bool IsYouTubeURL(const GURL& url) {
  return url.SchemeIsHTTPOrHTTPS() && IsYouTubeHost(url.host());
}

// The same requests YouTubeAdBlock.swift's content rules drop.
bool IsYouTubeAdRequest(const GURL& url) {
  if (!url.SchemeIsHTTPOrHTTPS()) {
    return false;
  }
  std::string_view host = url.host();
  if (HostIs(host, "doubleclick.net") ||
      HostIs(host, "googlesyndication.com") ||
      HostIs(host, "googleadservices.com")) {
    return true;
  }
  std::string_view path = url.path();
  if (HostIs(host, "youtube.com")) {
    return base::StartsWith(path, "/api/stats/ads") ||
           base::StartsWith(path, "/pagead/") ||
           base::StartsWith(path, "/ptracking") ||
           base::StartsWith(path, "/get_midroll");
  }
  // Ad video segments are served from the same CDN as the video, marked with
  // ctier=L.
  if (HostIs(host, "googlevideo.com") &&
      base::StartsWith(path, "/videoplayback")) {
    std::string_view query = url.query();
    return query.starts_with("ctier=L") ||
           query.find("&ctier=L") != std::string_view::npos;
  }
  return false;
}

class YouTubeAdThrottle : public blink::URLLoaderThrottle {
 public:
  YouTubeAdThrottle() = default;
  ~YouTubeAdThrottle() override = default;

  // blink::URLLoaderThrottle:
  void DetachFromCurrentSequence() override {}
  void WillStartRequest(network::ResourceRequest* request,
                        bool* defer) override {
    if (IsYouTubeAdRequest(request->url)) {
      delegate_->CancelWithError(net::ERR_BLOCKED_BY_CLIENT);
    }
  }
  void WillRedirectRequest(
      net::RedirectInfo* redirect_info,
      const network::mojom::URLResponseHead& response_head,
      bool* defer,
      network::HttpRequestHeadersUpdateParams* headers_update_params)
      override {
    if (IsYouTubeAdRequest(redirect_info->new_url)) {
      delegate_->CancelWithError(net::ERR_BLOCKED_BY_CLIENT);
    }
  }
};

}  // namespace

void InjectYouTubeAdBlock(content::RenderFrame* render_frame) {
  if (!render_frame) {
    return;
  }
  blink::WebLocalFrame* frame = render_frame->GetWebFrame();
  if (!frame || !IsYouTubeURL(GURL(frame->GetDocument().Url()))) {
    return;
  }
  frame->ExecuteScript(
      blink::WebScriptSource(blink::WebString::FromUtf8(kPageScript)));
}

std::unique_ptr<blink::URLLoaderThrottle> MaybeCreateYouTubeAdThrottle(
    const network::ResourceRequest& request) {
  // Only requests a YouTube page makes; other sites are left alone. The URL
  // is checked in the throttle so a redirect to an ad host is caught too.
  const std::optional<url::Origin>& initiator = request.request_initiator;
  if (!initiator || !IsYouTubeHost(initiator->host())) {
    return nullptr;
  }
  return std::make_unique<YouTubeAdThrottle>();
}

}  // namespace parallax
