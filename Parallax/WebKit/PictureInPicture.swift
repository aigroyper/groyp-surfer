import WebKit

/// Asks the page to float the video that was right-clicked, or the largest one playing.
enum PictureInPicture {
    /// Function body for `callAsyncJavaScript`. A returned promise is waited on.
    static let script = """
    var marked = document.querySelector("[data-px-context='1']");
    var videos = Array.prototype.slice.call(document.querySelectorAll("video"));
    var video = marked && marked.tagName === "VIDEO" ? marked : null;
    if (!video) {
      video = videos.filter(function (item) { return !item.paused && item.videoWidth > 0; })
        .sort(function (a, b) { return (b.videoWidth * b.videoHeight) - (a.videoWidth * a.videoHeight); })[0] || null;
    }
    if (!video && videos.length === 1) video = videos[0];
    if (!video || !video.requestPictureInPicture) return "none";
    if (document.pictureInPictureElement) {
      document.exitPictureInPicture();
      return "exit";
    }
    var request = function () { return video.requestPictureInPicture(); };
    var play = video.play();
    if (play && play.then) {
      return play.catch(function () {}).then(request).then(function () { return "ok"; }).catch(function () { return "fail"; });
    }
    return request().then(function () { return "ok"; }).catch(function () { return "fail"; });
    """

    @MainActor
    static func toggle(in webView: WKWebView, failed: @escaping () -> Void) {
        webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            let text: String?
            if case .success(let value) = result { text = value as? String } else { text = nil }
            if text != "ok" && text != "exit" { failed() }
        }
    }
}
