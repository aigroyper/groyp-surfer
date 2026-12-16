import AppKit
import WebKit

/// Floats the video that was right-clicked, or the largest one playing, in a system
/// picture-in-picture window. Works when the site hides its own control (X, YouTube's
/// player menu) by clearing `disablePictureInPicture` first, as Chrome's menu does.
enum PictureInPicture {
    /// Function body for `callAsyncJavaScript`. A returned promise is waited on.
    static let script = """
    var videos = Array.prototype.slice.call(document.querySelectorAll("video"));
    // WebKit can float a video without setting pictureInPictureElement, so check both.
    var floating = document.pictureInPictureElement || videos.filter(function (item) {
      return item.webkitPresentationMode === "picture-in-picture";
    })[0];
    if (floating) {
      if (floating.webkitSetPresentationMode) { floating.webkitSetPresentationMode("inline"); return "exit"; }
      return document.exitPictureInPicture().then(function () { return "exit"; }, function () { return "exit"; });
    }
    var marked = document.querySelector("[data-px-context='1']");
    var video = marked && marked.tagName === "VIDEO" ? marked : null;
    var area = function (item) {
      var box = item.getBoundingClientRect();
      return Math.max(box.width * box.height, item.videoWidth * item.videoHeight);
    };
    if (!video) {
      video = videos.filter(function (item) { return !item.paused && item.readyState > 0; })
        .sort(function (a, b) { return area(b) - area(a); })[0] || null;
    }
    if (!video) {
      video = videos.filter(function (item) { return item.readyState > 0; })
        .sort(function (a, b) { return area(b) - area(a); })[0] || null;
    }
    if (!video && videos.length === 1) video = videos[0];
    if (!video || !video.requestPictureInPicture) return "none";
    // Sites such as X set this to hide the control. The person asked for it from the browser.
    if (video.disablePictureInPicture) video.disablePictureInPicture = false;
    video.removeAttribute("disablepictureinpicture");
    var request = function () { return video.requestPictureInPicture(); };
    var done = function () { return "ok"; };
    var failed = function () { return "fail"; };
    var start = video.paused ? video.play() : null;
    if (start && start.then) return start.catch(function () {}).then(request).then(done, failed);
    return request().then(done, failed);
    """

    /// Toggles picture in picture. `failed` runs when the page has no video that can float.
    @MainActor
    static func toggle(in webView: WKWebView, entered: (() -> Void)? = nil, exited: (() -> Void)? = nil,
                       failed: @escaping () -> Void) {
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            let text: String?
            if case .success(let value) = result { text = value as? String } else { text = nil }
            switch text {
            case "ok": entered?()
            case "exit": exited?()
            default: failed()
            }
        }
    }

    /// Which playing video may float when the person leaves its tab: `qualifies(video, box, width,
    /// height)`, with the video's on-screen box and the window's size. One playing with sound, or a
    /// muted live stream filling a good part of the window (X and Kick start live video muted).
    /// A muted video that loops or has an end is page decoration, such as the background video on
    /// claude.ai's sign-in page, or a clip in a feed, and stays in the page.
    static let autoFloatRule = """
    var qualifies = function (v, box, width, height) {
      if (v.paused || v.ended || v.readyState < 2 || box.width < 200 || box.height < 120) return false;
      if (!v.muted && v.volume > 0) return true;
      return !v.loop && !isFinite(v.duration) && box.width * box.height >= 0.3 * width * height;
    };
    """

    /// Floats the largest video that `autoFloatRule` allows. Does nothing when a video on the page
    /// is already floating.
    static let autoEnterScript = autoFloatRule + """
    if (document.pictureInPictureElement) return "none";
    var videos = Array.prototype.slice.call(document.querySelectorAll("video"));
    if (videos.some(function (v) { return v.webkitPresentationMode === "picture-in-picture"; })) return "none";
    var video = videos.filter(function (v) {
      return qualifies(v, v.getBoundingClientRect(), innerWidth, innerHeight);
    }).sort(function (a, b) {
      var x = a.getBoundingClientRect(), y = b.getBoundingClientRect();
      return y.width * y.height - x.width * x.height;
    })[0];
    if (!video || !video.requestPictureInPicture) return "none";
    if (video.disablePictureInPicture) video.disablePictureInPicture = false;
    video.removeAttribute("disablepictureinpicture");
    return video.requestPictureInPicture().then(function () { return "ok"; }, function () { return "fail"; });
    """

    /// Puts a floating video back into the page and keeps it playing.
    static let exitScript = """
    var video = document.pictureInPictureElement || Array.prototype.slice.call(document.querySelectorAll("video"))
      .filter(function (v) { return v.webkitPresentationMode === "picture-in-picture"; })[0];
    if (!video) return "none";
    if (video.webkitSetPresentationMode) video.webkitSetPresentationMode("inline");
    else document.exitPictureInPicture();
    return "exit";
    """

    /// Whether leaving this tab should float its video: it is playing with sound and not floating yet.
    @MainActor
    static func shouldAutoFloat(_ tab: BrowserTab) -> Bool {
        !tab.isPictureInPicture && tab.isPlayingVideo && !tab.isAudioMuted && !tab.isAsleep && !tab.isStartPage
    }

    /// Floats the tab's playing video when the person leaves it (see `autoEnterScript`).
    /// `done` runs once, when the page answers or after 2 s.
    @MainActor
    static func autoFloat(_ tab: BrowserTab, entered: ((BrowserTab) -> Void)? = nil, done: (() -> Void)? = nil) {
        // Minimizing reports both "will minimize" and "covered": ask the page once.
        guard shouldAutoFloat(tab), asking.insert(tab.id).inserted else { done?(); return }
        var finished = false
        let id = tab.id
        let finish = {
            if finished { return }
            finished = true
            asking.remove(id)
            done?()
        }
        tab.webView.callAsyncJavaScript(autoEnterScript, arguments: [:], in: nil, in: .page) { [weak tab] result in
            if case .success(let value) = result, value as? String == "ok", let tab {
                tab.isPictureInPicture = true
                tab.floatedAutomatically = true
                entered?(tab)
            }
            finish()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { finish() }
    }

    /// Tabs whose page is being asked to float right now.
    @MainActor private static var asking = Set<UUID>()

    /// Back on the tab: a float that started on its own goes back into the page.
    @MainActor
    static func autoReturn(_ tab: BrowserTab) {
        guard tab.floatedAutomatically, tab.isPictureInPicture else { return }
        tab.floatedAutomatically = false
        LiveChatPopout.shared.closeIfOpened(withFloat: tab)
        tab.webView.callAsyncJavaScript(exitScript, arguments: [:], in: nil, in: .page, completionHandler: nil)
    }

    static let handlerName = "groypPictureInPicture"

    /// Tells the browser when a video in this frame starts or stops floating, including when the
    /// person closes the floating window itself, and (main frame only) whether a video is playing
    /// with sound, so leaving the tab can float it without asking the page first.
    /// Runs in the isolated world in every frame.
    static let pageSource = """
    (() => {
      const top = window === window.top;
      const post = body => { try { webkit.messageHandlers.groypPictureInPicture.postMessage(body); } catch (e) {} };
      let last = false;
      const report = () => {
        const active = Array.prototype.some.call(document.querySelectorAll("video"), v =>
          v.webkitPresentationMode === "picture-in-picture") || !!document.pictureInPictureElement;
        if (active === last) return;
        last = active;
        post({active});
      };
      let lastPlaying = false;
      // Playing with sound, or muted but filling a good part of the window (a live stream left muted).
      // Muted clips in a feed are smaller and don't count.
      const counts = v => {
        if (v.paused || v.ended) return false;
        if (!v.muted && v.volume > 0) return true;
        const box = v.getBoundingClientRect();
        return box.width * box.height >= 0.3 * innerWidth * innerHeight;
      };
      const reportPlaying = () => {
        const playing = Array.prototype.some.call(document.querySelectorAll("video"), counts);
        if (playing === lastPlaying) return;
        lastPlaying = playing;
        post({playing});
      };
      // A new main document means the old page's floating video is gone.
      if (top) post({active: false, playing: false});
      for (const name of ["webkitpresentationmodechanged", "enterpictureinpicture", "leavepictureinpicture"]) {
        document.addEventListener(name, () => setTimeout(report, 0), true);
      }
      if (top) {
        for (const name of ["play", "playing", "pause", "ended", "volumechange", "emptied", "timeupdate"]) {
          document.addEventListener(name, event => {
            if (event.target instanceof HTMLVideoElement) setTimeout(reportPlaying, 0);
          }, true);
        }
      }
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
    }
}


/// Automatic picture in picture when the window leaves the screen, as in Chromium: minimizing it,
/// hiding the app (⌘H), or another window covering it completely. Coming back puts the video
/// back into the page. Switching to another app with the window still in view does nothing.
@MainActor
enum WindowVisibilityFloat {
    /// Whether a window in this occlusion state counts as out of view.
    static func isOutOfView(_ state: NSWindow.OcclusionState, isMiniaturized: Bool) -> Bool {
        isMiniaturized || !state.contains(.visible)
    }

    /// Watches one browser window. Returns the observers to keep.
    static func observe(_ window: NSWindow, store: TabStore) -> [NSObjectProtocol] {
        let center = NotificationCenter.default
        var observers: [NSObjectProtocol] = []
        let left: @Sendable (Notification) -> Void = { [weak store] _ in MainActor.assumeIsolated { store?.windowLeftView() } }
        let back: @Sendable (Notification) -> Void = { [weak store] _ in MainActor.assumeIsolated { store?.windowCameBack() } }
        observers.append(center.addObserver(forName: NSWindow.willMiniaturizeNotification, object: window, queue: .main, using: left))
        observers.append(center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main, using: back))
        observers.append(center.addObserver(forName: NSApplication.willHideNotification, object: nil, queue: .main, using: left))
        observers.append(center.addObserver(forName: NSApplication.didUnhideNotification, object: nil, queue: .main, using: back))
        observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                            queue: .main) { [weak store, weak window] _ in
            MainActor.assumeIsolated {
                guard let store, let window, window.isVisible || window.isMiniaturized else { return }
                if isOutOfView(window.occlusionState, isMiniaturized: window.isMiniaturized) {
                    store.windowLeftView()
                } else if !NSApp.isHidden {
                    store.windowCameBack()
                }
            }
        })
        return observers
    }
}

extension TabStore {
    /// This window went out of view: float the selected tab's playing video (Automatic picture in picture).
    func windowLeftView() {
        // A video in its own fullscreen window covers this one: that isn't leaving it.
        guard settings.autoPictureInPicture, let tab = selectedTab,
              tab.webView.fullscreenState == .notInFullscreen else { return }
        PictureInPicture.autoFloat(tab, entered: { [weak self] in self?.popOutLiveChatWithFloat($0) })
    }

    /// This window is in view again: a video that floated on its own goes back into the page.
    func windowCameBack() {
        guard let tab = selectedTab else { return }
        PictureInPicture.autoReturn(tab)
    }
}
