import WebKit

/// Tells the browser the main frame has something on screen.
///
/// `WKWebView.isLoading` stays true while subframes and long-polls are open, so the
/// progress bar and the agent would otherwise wait for a "complete" that never comes.
/// This runs in the isolated world after the main document is parsed, then on the next
/// frame, which is the first paint of that document.
enum PagePaint {
    static let handlerName = "parallaxPaint"

    static let pageSource = """
    (() => {
      const ping = () => {
        try { webkit.messageHandlers.parallaxPaint.postMessage({type:"paint"}); } catch (e) {}
      };
      const schedule = () => requestAnimationFrame(ping);
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", schedule, {once:true});
      else schedule();
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)
    }
}
