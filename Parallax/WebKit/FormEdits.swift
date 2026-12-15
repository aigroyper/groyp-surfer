import WebKit

/// Tells the tab whether the person has typed into a field on the page and not sent it, so Memory
/// Saver leaves the tab loaded, as Chrome protects a tab with form edits.
///
/// Only the person's own input counts (`isTrusted`), so a page can't keep itself loaded this way.
/// The state is sent when it changes and again when the page is hidden, the moment that matters:
/// a field emptied by the page (a chat box after sending) stops counting then.
enum FormEdits {
    static let handlerName = "parallaxFormEdits"

    static let pageSource = """
    (() => {
      const edited = new Set();
      let reported = false;
      const isField = (el) => el instanceof Element &&
        (el.isContentEditable || el.matches('input, textarea, select'));
      const holdsEdit = (el) => {
        if (el.isContentEditable) return (el.textContent || '').trim() !== '';
        if (el.tagName === 'SELECT') return [...el.options].some(o => o.selected !== o.defaultSelected);
        if (el.type === 'checkbox' || el.type === 'radio') return el.checked !== el.defaultChecked;
        return (el.value || '') !== (el.defaultValue || '');
      };
      const dirty = () => {
        for (const el of edited) {
          if (!el.isConnected) { edited.delete(el); continue; }
          if (holdsEdit(el)) return true;
        }
        return false;
      };
      const report = () => {
        const now = dirty();
        if (now === reported) return;
        reported = now;
        try { webkit.messageHandlers.parallaxFormEdits.postMessage({edited: now}); } catch (e) {}
      };
      const note = (e) => {
        if (!e.isTrusted) return;
        let el = (e.composedPath && e.composedPath()[0]) || e.target;
        if (!isField(el)) return;
        if (el.isContentEditable) { while (el.parentElement && el.parentElement.isContentEditable) el = el.parentElement; }
        edited.add(el);
        report();
      };
      addEventListener('input', note, true);
      addEventListener('change', note, true);
      addEventListener('submit', () => setTimeout(report, 0), true);
      addEventListener('reset', () => setTimeout(report, 0), true);
      document.addEventListener('visibilitychange', () => { if (document.hidden) report(); });
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    }
}
