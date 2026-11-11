import WebKit

/// Keeps the page highlight attached to the assistant column.
///
/// Clicking the composer resigns the web view, and WebKit then clears
/// `window.getSelection()`. The listener records the highlight while it still
/// exists and paints it back with the CSS Highlight API, so the text stays on
/// the page and in the next message.
enum SelectionQuote {
    static let handlerName = "parallaxQuote"

    static let pageSource = """
    (() => {
      if (window.__pxQuote) return;
      window.__pxQuote = true;
      let savedText = "";
      let savedRange = null;
      let token = 0;

      function selection() {
        return window.getSelection ? window.getSelection() : null;
      }

      function textOf(sel) {
        return String(sel && sel.toString ? sel.toString() : "").replace(/\\s+/g, " ").trim().slice(0, 2000);
      }

      function post(text) {
        try { webkit.messageHandlers.parallaxQuote.postMessage({ text: text }); } catch (e) {}
      }

      function paint() {
        try {
          if (!savedRange || typeof Highlight !== "function" || !CSS.highlights) return;
          CSS.highlights.set("parallax-quote", new Highlight(savedRange));
        } catch (e) {}
      }

      function erase() {
        try { if (CSS.highlights) CSS.highlights.delete("parallax-quote"); } catch (e) {}
      }

      function mount() {
        const root = document.documentElement || document.head;
        if (!root || root.querySelector("style[data-px-quote]")) return;
        const style = document.createElement("style");
        style.setAttribute("data-px-quote", "1");
        style.textContent = "::highlight(parallax-quote){background-color:Highlight;color:HighlightText;}";
        root.appendChild(style);
      }
      if (document.documentElement) mount();
      else document.addEventListener("DOMContentLoaded", mount, { once: true });

      document.addEventListener("selectionchange", () => {
        const sel = selection();
        const text = textOf(sel);
        if (text && sel && sel.rangeCount) {
          token++;
          savedText = text;
          try { savedRange = sel.getRangeAt(0).cloneRange(); } catch (e) { savedRange = null; }
          paint();
          post(savedText);
          return;
        }
        const ticket = ++token;
        setTimeout(() => {
          if (ticket !== token) return;
          if (!document.hasFocus()) return;
          if (textOf(selection())) return;
          savedText = "";
          savedRange = null;
          erase();
          post("");
        }, 80);
      });

      window.__pxQuoteClear = () => {
        token++;
        savedText = "";
        savedRange = null;
        erase();
        const sel = selection();
        if (sel) sel.removeAllRanges();
        post("");
      };
    })();
    """

    static let clearSource = "(() => { try { window.__pxQuoteClear && window.__pxQuoteClear(); } catch (e) {} })()"

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }

    /// Same document, ignoring a fragment jump.
    static func sameDocument(_ message: URL, _ page: URL) -> Bool {
        func key(_ url: URL) -> String {
            guard let range = url.absoluteString.range(of: "#") else { return url.absoluteString }
            return String(url.absoluteString[..<range.lowerBound])
        }
        return key(message) == key(page)
    }
}
