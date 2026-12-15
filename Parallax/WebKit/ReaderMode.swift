import SwiftUI
import WebKit

/// An article pulled out of a page for Reader (⇧⌘R).
struct ReaderArticle: Equatable {
    var title: String
    var byline: String
    var site: String
    /// Cleaned article HTML: headings, paragraphs, lists, quotes, code, figures and links only.
    var html: String
    var pageURL: URL
    var wordCount: Int

    var minutes: Int { max(1, Int((Double(wordCount) / 230).rounded())) }
}

/// Finds the main article on a page and rebuilds it as plain, safe HTML. Runs in the browser's
/// own script world, so the page can't see or change it.
enum ReaderMode {
    /// Fewer words than this is not an article (a home page, a search result, an app).
    static let minimumWords = 180

    static let extractScript = #"""
    const SKIP = new Set(['SCRIPT','STYLE','NOSCRIPT','IFRAME','FORM','BUTTON','INPUT','SELECT','TEXTAREA','NAV','ASIDE','FOOTER','HEADER','SVG','CANVAS','VIDEO','AUDIO','OBJECT','EMBED','DIALOG','TEMPLATE']);
    const NOISE = /(comment|share|social|related|promo|sponsor|advert|\bads?\b|newsletter|subscribe|sidebar|footer|cookie|banner|popup|modal|breadcrumb|toolbar|menu|nav|infobox|navbox|hatnote|metadata|editsection|reflist|references)/i;
    const KEEP = new Set(['P','H1','H2','H3','H4','H5','H6','UL','OL','LI','BLOCKQUOTE','PRE','CODE','FIGURE','FIGCAPTION','IMG','A','EM','STRONG','B','I','BR','HR','TABLE','THEAD','TBODY','TR','TD','TH','SUP','SUB','DL','DT','DD']);

    function words(text) { return (text.trim().match(/\S+/g) || []).length; }
    function hidden(el) {
      const s = getComputedStyle(el);
      return s.display === 'none' || s.visibility === 'hidden';
    }
    function score(el) {
      let total = 0;
      for (const p of el.querySelectorAll('p')) {
        const n = words(p.innerText || '');
        if (n >= 8) total += n;
      }
      const label = (el.className || '') + ' ' + (el.id || '');
      if (NOISE.test(label)) total *= 0.3;
      return total;
    }

    let best = document.querySelector('article');
    let bestScore = best ? score(best) : 0;
    const candidates = document.querySelectorAll('main, [role=main], article, section, div');
    for (const el of candidates) {
      if (el.querySelectorAll('p').length < 3) continue;
      const s = score(el);
      // Prefer the tightest container: a child holding most of the text beats its parent.
      if (s > bestScore * 1.1 || (best && best.contains(el) && s > bestScore * 0.8)) { best = el; bestScore = s; }
    }
    if (!best) return null;

    function clean(node, out) {
      for (const child of node.childNodes) {
        if (child.nodeType === Node.TEXT_NODE) { out.appendChild(document.createTextNode(child.textContent)); continue; }
        if (child.nodeType !== Node.ELEMENT_NODE) continue;
        const tag = child.tagName;
        if (SKIP.has(tag)) continue;
        const label = (child.className && child.className.baseVal === undefined ? child.className : '') + ' ' + (child.id || '');
        if (NOISE.test(label) && words(child.innerText || '') < 80) continue;
        if (hidden(child)) continue;
        if (!KEEP.has(tag)) { clean(child, out); continue; }
        const copy = document.createElement(tag);
        if (tag === 'A') {
          const href = child.href || '';
          if (/^https?:/i.test(href)) copy.setAttribute('href', href);
        } else if (tag === 'IMG') {
          const src = child.currentSrc || child.src || '';
          if (!/^https?:/i.test(src) || (child.naturalWidth && child.naturalWidth < 80)) continue;
          copy.setAttribute('src', src);
          if (child.alt) copy.setAttribute('alt', child.alt);
          out.appendChild(copy);
          continue;
        }
        clean(child, copy);
        if (tag !== 'BR' && tag !== 'HR' && !copy.textContent.trim() && !copy.querySelector('img')) continue;
        out.appendChild(copy);
      }
    }
    const body = document.createElement('div');
    clean(best, body);
    const text = body.innerText || body.textContent || '';
    const meta = (name) => {
      const el = document.querySelector(`meta[name="${name}"], meta[property="${name}"]`);
      return el ? (el.getAttribute('content') || '').trim() : '';
    };
    const h1 = best.querySelector('h1') || document.querySelector('h1');
    const title = meta('og:title') || (h1 ? h1.innerText.trim() : '') || document.title;
    // The title is shown above the article, so a matching first heading is dropped.
    const first = body.querySelector('h1');
    if (first && first.innerText.trim() === title) first.remove();
    return {
      title: title,
      byline: meta('author') || meta('article:author') || '',
      site: meta('og:site_name') || location.hostname.replace(/^www\./, ''),
      html: body.innerHTML,
      words: words(text)
    };
    """#

    /// Cheap check after a page loads: enough paragraph text to be worth a Reader button.
    static let availabilityScript = #"""
    let n = 0;
    for (const p of document.querySelectorAll('p')) {
      n += ((p.innerText || '').match(/\S+/g) || []).length;
      if (n >= \#(minimumWords)) return true;
    }
    return false;
    """#

    @MainActor
    static func checkAvailable(in webView: WKWebView, completion: @escaping (Bool) -> Void) {
        webView.callAsyncJavaScript(availabilityScript, arguments: [:], in: nil, in: .defaultClient) { result in
            completion(((try? result.get()) as? NSNumber)?.boolValue ?? false)
        }
    }

    @MainActor
    static func extract(from webView: WKWebView, completion: @escaping (ReaderArticle?) -> Void) {
        guard let pageURL = webView.url else { completion(nil); return }
        webView.callAsyncJavaScript(extractScript, arguments: [:], in: nil, in: .defaultClient) { result in
            guard let dict = (try? result.get()) as? [String: Any],
                  let html = dict["html"] as? String,
                  let count = (dict["words"] as? NSNumber)?.intValue, count >= minimumWords else {
                completion(nil)
                return
            }
            completion(ReaderArticle(title: dict["title"] as? String ?? "", byline: dict["byline"] as? String ?? "",
                                     site: dict["site"] as? String ?? "", html: html, pageURL: pageURL, wordCount: count))
        }
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The page shown in the Reader view. Scripts never run there.
    static func document(for article: ReaderArticle, dark: Bool, fontSize: Int) -> String {
        let bg = dark ? "#111214" : "#fbfaf7"
        let fg = dark ? "#e7e5e1" : "#1c1b19"
        let muted = dark ? "#9a978f" : "#6b675f"
        let link = dark ? "#9cc2ff" : "#1a56c4"
        let meta = [article.site, article.byline, "\(article.minutes) min read"].filter { !$0.isEmpty }.map(escape).joined(separator: " · ")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src https: http: data:; style-src 'unsafe-inline'">
        <meta name="viewport" content="width=device-width">
        <style>
        html { background: \(bg); }
        body { color: \(fg); font: \(fontSize)px/1.65 ui-serif, "New York", Georgia, serif; max-width: 680px; margin: 0 auto; padding: 56px 28px 96px; }
        h1.title { font: 700 \(fontSize + 14)px/1.2 -apple-system, system-ui, sans-serif; margin: 0 0 12px; }
        .meta { font: 13px/1.4 -apple-system, system-ui, sans-serif; color: \(muted); margin-bottom: 36px; letter-spacing: .02em; }
        h2, h3, h4 { font-family: -apple-system, system-ui, sans-serif; line-height: 1.3; margin: 1.6em 0 .5em; }
        img { max-width: 100%; height: auto; display: block; margin: 1.2em auto; }
        figcaption { font: 13px/1.4 -apple-system, system-ui, sans-serif; color: \(muted); text-align: center; }
        a { color: \(link); text-decoration: none; } a:hover { text-decoration: underline; }
        blockquote { margin: 1.2em 0; padding-left: 1em; border-left: 3px solid \(muted); color: \(muted); }
        pre, code { font: 0.85em ui-monospace, Menlo, monospace; } pre { overflow-x: auto; padding: 12px; background: rgba(127,127,127,.12); }
        table { border-collapse: collapse; } td, th { border: 1px solid rgba(127,127,127,.3); padding: 4px 8px; }
        hr { border: 0; border-top: 1px solid rgba(127,127,127,.3); }
        </style><title>\(escape(article.title))</title></head><body>
        <h1 class="title">\(escape(article.title))</h1>
        <div class="meta">\(meta)</div>
        \(article.html)
        </body></html>
        """
    }
}

/// The Reader page over the tab's own page. Its web view has JavaScript off and keeps no data.
/// A link click opens in the tab and closes Reader.
struct ReaderView: NSViewRepresentable {
    let article: ReaderArticle
    let dark: Bool
    let fontSize: Int
    /// A Tor window passes its own store, so the article's images load through tor too.
    var dataStore: WKWebsiteDataStore? = nil
    let openLink: (URL, Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore ?? .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.openLink = openLink
        let key = "\(article.pageURL.absoluteString)|\(dark)|\(fontSize)"
        guard context.coordinator.loadedKey != key else { return }
        context.coordinator.loadedKey = key
        view.loadHTMLString(ReaderMode.document(for: article, dark: dark, fontSize: fontSize), baseURL: article.pageURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedKey = ""
        var openLink: ((URL, Bool) -> Void)?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // The Reader document itself (loadHTMLString) arrives as an "other" navigation.
            if action.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            if let url = action.request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
               action.navigationType == .linkActivated {
                openLink?(url, action.modifierFlags.contains(.command))
            }
            decisionHandler(.cancel)
        }
    }
}
