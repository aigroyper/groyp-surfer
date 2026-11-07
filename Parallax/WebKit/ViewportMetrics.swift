import WebKit

/// WKWebView reports `window.outerWidth` and `window.outerHeight` as 0. Safari does not.
///
/// Rumble sizes its layout with `Math.min(innerWidth, outerWidth)`. A 0 collapses that to a
/// phone width, so Comments moves into the mobile drawer. Desktop CSS hides that drawer at
/// 900px and wider, while the drawer script sets `overflow: hidden` and `touch-action: none`
/// on the body. The page stops scrolling and the comments never appear.
///
/// The patch runs at document start in the page world, and only replaces a 0. A real positive
/// value from WebKit is left alone.
enum ViewportMetrics {
    static let pageSource = """
    (function () {
      function patch(name, fallbackName) {
        var desc = Object.getOwnPropertyDescriptor(window, name);
        if (!desc || typeof desc.get !== "function" || desc.configurable === false) return;
        var original = desc.get;
        Object.defineProperty(window, name, {
          configurable: true,
          enumerable: desc.enumerable,
          get: function () {
            var value = original.call(window);
            if (typeof value === "number" && value > 0) return value;
            var fallback = window[fallbackName];
            return typeof fallback === "number" && fallback > 0 ? fallback : value;
          },
          set: desc.set
        });
      }
      patch("outerWidth", "innerWidth");
      patch("outerHeight", "innerHeight");
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }
}
