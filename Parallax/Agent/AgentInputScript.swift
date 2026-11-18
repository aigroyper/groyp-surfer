import Foundation

/// Page scripts behind the real-input tools (hover, drag, double and right click, uploads).
/// They find where a control is; `AgentInput` then sends macOS mouse and key events there,
/// so the page sees trusted events, as from a person. They run in the isolated `parallax.agent` world.
enum AgentInputScript {
    private static func js(_ s: String) -> String { AgentPageScript.jsString(s) }

    /// Shared helpers on top of the page-script prelude.
    private static let helpers = """
    // Client rect in the top document's CSS pixels, through same-origin iframes.
    function topRect(el) {
      const r = el.getBoundingClientRect();
      let x = r.left, y = r.top;
      let win = el.ownerDocument.defaultView;
      try {
        while (win && win.frameElement) {
          const f = win.frameElement, fr = f.getBoundingClientRect();
          x += fr.left + (f.clientLeft || 0);
          y += fr.top + (f.clientTop || 0);
          win = f.ownerDocument.defaultView;
        }
      } catch (e) { /* a cross-origin parent stops the walk */ }
      return {x, y, w: r.width, h: r.height};
    }
    // HTML drag-and-drop source: draggable=true, or a link or image the browser drags by default.
    function dragSource(el) {
      let node = el;
      while (node && node.nodeType === 1) {
        const attr = node.getAttribute("draggable");
        if (attr === "true") return node;
        if (attr === "false") return null;
        if ((node.tagName === "A" && node.hasAttribute("href")) || node.tagName === "IMG") return node;
        node = parentOf(node);
      }
      return null;
    }
    function fileInputFor(el) {
      if (!el) return null;
      if (el.tagName === "INPUT" && String(el.type).toLowerCase() === "file") return el;
      if (el.tagName === "LABEL" && el.control && String(el.control.type).toLowerCase() === "file") return el.control;
      const inner = el.querySelector && el.querySelector("input[type=file]");
      if (inner) return inner;
      // A styled "Upload" button usually sits next to a hidden input in the same box.
      let node = parentOf(el);
      for (let i = 0; node && i < 3; i++, node = parentOf(node)) {
        const near = node.querySelectorAll ? node.querySelectorAll("input[type=file]") : [];
        if (near.length === 1) return near[0];
      }
      return null;
    }
    function rangeOf(el) {
      if (!el || el.tagName !== "INPUT" || String(el.type).toLowerCase() !== "range") return null;
      const min = Number(el.min || 0), max = Number(el.max || 100), value = Number(el.value);
      return {min, max, value, fraction: max > min ? (value - min) / (max - min) : 0};
    }
    function pointFor(el) {
      try { el.scrollIntoView({block:"center", inline:"center", behavior:"instant"}); }
      catch (e) { el.scrollIntoView({block:"center", inline:"center"}); }
      const r = topRect(el);
      let x = r.x + r.w / 2;
      const y = r.y + r.h / 2;
      // A slider is grabbed by its thumb, where its value sits, not its middle.
      const range = rangeOf(el);
      if (range) x = r.x + 8 + (r.w - 16) * range.fraction;
      const top = document.elementFromPoint(x, y);
      let covered = "";
      if (top && el.ownerDocument === document && top !== el && !el.contains(top) && !(top.contains && top.contains(el))) {
        covered = describe(top);
      }
      return {x, y, w: r.w, h: r.h, covered};
    }
    """

    /// Where to put the pointer for `ref`, or what is at a viewport point (CSS pixels).
    /// Refuses human checks. `role` names what the action is, for the error text.
    static func locate(ref: String, x: Double?, y: Double?) -> String {
        let px = x.map { String($0) } ?? "null", py = y.map { String($0) } ?? "null"
        return """
        (() => {
        \(AgentPageScript.prelude)
        \(helpers)
        const ref = \(js(ref));
        const px = \(px), py = \(py);
        let el = null, point = null;
        if (ref) {
          const found = refElement(ref);
          if (found.error) return JSON.stringify({ok:false, error: found.error});
          el = found.el;
          if (!visible(el)) return JSON.stringify({ok:false, error: "That control isn't visible. Scroll or open what holds it, then read_page again."});
          point = pointFor(el);
        } else if (px !== null && py !== null) {
          const vw = window.innerWidth, vh = window.innerHeight;
          if (px < 0 || py < 0 || px > vw || py > vh) return JSON.stringify({ok:false, error: "That point is outside the page (" + vw + "×" + vh + ")."});
          el = document.elementFromPoint(px, py);
          let inner = el;
          while (inner && inner.tagName === "IFRAME") {
            try {
              const r = inner.getBoundingClientRect(), doc = inner.contentDocument;
              const hit = doc && doc.elementFromPoint(px - r.left, py - r.top);
              if (!hit) break;
              inner = hit;
            } catch (e) { break; }
          }
          el = inner || el;
          point = {x: px, y: py, covered: ""};
        } else {
          return JSON.stringify({ok:false, error: "Need ref (from read_page) or coordinate [x, y] from a screenshot."});
        }
        if (!el) return JSON.stringify({ok:false, error: "Nothing at that point."});
        if (isHumanCheck(el)) return JSON.stringify({ok:false, error:"That is a human check (CAPTCHA). Ask the person to solve it, then read the page again."});
        flash(el);
        const file = fileInputFor(el.tagName === "INPUT" ? el : null);
        return JSON.stringify({ok:true, x: point.x, y: point.y, covered: point.covered,
          target: describe(el), ref: ref ? normalizeRef(ref) : "",
          fileInput: !!file, drag: !!dragSource(el), range: rangeOf(el),
          vw: window.innerWidth, vh: window.innerHeight});
        })()
        """
    }

    /// Watches for the page's own mouseover, to tell whether a real pointer move reached it.
    static let watchHover = """
    (() => {
      globalThis.__pxHoverSeen = false;
      document.addEventListener("mouseover", (e) => { if (e.isTrusted) globalThis.__pxHoverSeen = true; }, {capture: true, once: true});
      return JSON.stringify({ok: true});
    })()
    """

    static let hoverSeen = "String(globalThis.__pxHoverSeen === true)"

    /// Hover as page events, when WebKit holds real pointer moves (a window that isn't key or drawing):
    /// pointerover, pointerenter, mouseover, mouseenter and mousemove on the control and its parents.
    /// Script hover menus open; CSS :hover styles don't.
    static func syntheticHover(x: Double, y: Double) -> String {
        """
        (() => {
        \(AgentPageScript.prelude)
        const el = document.elementFromPoint(\(x), \(y));
        if (!el) return JSON.stringify({ok:false, error:"Nothing at that point."});
        const at = {clientX: \(x), clientY: \(y), cancelable: true, composed: true, view: window};
        const fire = (node, type, bubbles) => {
          const init = Object.assign({}, at, {bubbles});
          const ev = type.startsWith("pointer") ? new PointerEvent(type, Object.assign({pointerId: 1, pointerType: "mouse", isPrimary: true}, init)) : new MouseEvent(type, init);
          node.dispatchEvent(ev);
        };
        fire(el, "pointerover", true);
        fire(el, "mouseover", true);
        let node = el;
        const chain = [];
        while (node && node.nodeType === 1) { chain.unshift(node); node = parentOf(node); }
        for (const n of chain) { fire(n, "pointerenter", false); fire(n, "mouseenter", false); }
        fire(el, "pointermove", true);
        fire(el, "mousemove", true);
        return JSON.stringify({ok:true});
        })()
        """
    }

    /// HTML drag-and-drop (draggable=true, links, images) as the DragEvent sequence a person's drag fires.
    /// Real mouse drags can't run these: WebKit hands them to an AppKit drag session.
    static func html5Drag(fromRef: String, fromX: Double, fromY: Double, toRef: String, toX: Double, toY: Double) -> String {
        """
        (() => {
        \(AgentPageScript.prelude)
        \(helpers)
        const pick = (ref, x, y) => {
          if (ref) { const f = refElement(ref); return f.error ? f : {el: f.el}; }
          const el = document.elementFromPoint(x, y);
          return el ? {el} : {error: "Nothing at that point."};
        };
        const a = pick(\(js(fromRef)), \(fromX), \(fromY));
        if (a.error) return JSON.stringify({ok:false, error: a.error});
        const b = pick(\(js(toRef)), \(toX), \(toY));
        if (b.error) return JSON.stringify({ok:false, error: b.error});
        const src = dragSource(a.el) || a.el;
        const ra = src.getBoundingClientRect(), rb = b.el.getBoundingClientRect();
        const start = {clientX: ra.left + ra.width / 2, clientY: ra.top + ra.height / 2};
        const end = {clientX: rb.left + rb.width / 2, clientY: rb.top + rb.height / 2};
        let dt = null;
        try { dt = new DataTransfer(); } catch (e) { dt = null; }
        const fire = (el, type, at) => {
          let ev;
          try { ev = new DragEvent(type, Object.assign({bubbles:true, cancelable:true, composed:true, dataTransfer: dt}, at)); }
          catch (e) { ev = new Event(type, {bubbles:true, cancelable:true}); try { Object.defineProperty(ev, "dataTransfer", {value: dt}); } catch (e2) {} }
          return el.dispatchEvent(ev);
        };
        flash(src);
        if (!fire(src, "dragstart", start)) return JSON.stringify({ok:false, error:"The page cancelled the drag."});
        fire(src, "drag", start);
        fire(b.el, "dragenter", end);
        const accepts = !fire(b.el, "dragover", end);
        let dropped = false;
        if (accepts) { fire(b.el, "drop", end); dropped = true; }
        else fire(b.el, "dragleave", end);
        fire(src, "dragend", end);
        flash(b.el);
        return JSON.stringify({ok:true, method:"html5", from: describe(src), to: describe(b.el), dropped,
          note: dropped ? "" : "The target didn't accept the drop (no dragover handler)."});
        })()
        """
    }

    /// Sets a slider to where a drag ended, when real pointer moves didn't reach the page:
    /// the value from the end point's place along the track, then `input` and `change`.
    static func setRange(ref: String, endX: Double) -> String {
        """
        (() => {
        \(AgentPageScript.prelude)
        \(helpers)
        const found = refElement(\(js(ref)));
        if (found.error) return JSON.stringify({ok:false, error: found.error});
        const el = found.el, range = rangeOf(el);
        if (!range) return JSON.stringify({ok:false, error:"not a slider"});
        const r = topRect(el);
        const t = Math.min(1, Math.max(0, (\(endX) - r.x - 8) / Math.max(1, r.w - 16)));
        const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value").set;
        setter.call(el, String(range.min + t * (range.max - range.min)));
        el.dispatchEvent(new Event("input", {bubbles:true}));
        el.dispatchEvent(new Event("change", {bubbles:true}));
        return JSON.stringify({ok:true, value: el.value});
        })()
        """
    }

    static func rangeValue(ref: String) -> String {
        """
        (() => {
        \(AgentPageScript.prelude)
        const found = refElement(\(js(ref)));
        return JSON.stringify({ok: !found.error, value: found.el ? String(found.el.value) : ""});
        })()
        """
    }

    /// The file input behind a ref (the input itself, its label, or the styled button next to it).
    static func fileInput(ref: String) -> String {
        """
        (() => {
        \(AgentPageScript.prelude)
        \(helpers)
        const found = refElement(\(js(ref)));
        if (found.error) return JSON.stringify({ok:false, error: found.error});
        const input = fileInputFor(found.el);
        if (!input) return JSON.stringify({ok:false, error:"No file upload field at that ref. Use the ref of the upload button or file field from read_page."});
        if (input.disabled) return JSON.stringify({ok:false, error:"That upload field is disabled."});
        flash(found.el);
        return JSON.stringify({ok:true, target: describe(found.el), accept: String(input.accept || ""), multiple: !!input.multiple});
        })()
        """
    }

    /// Puts files in the input behind `ref`, as a person choosing them would: `input`, then `change`.
    /// Called with `callAsyncJavaScript` and arguments `ref` and `files` ([{name, type, data}] in base64).
    static let setFiles = """
    \(AgentPageScript.prelude)
    \(helpers)
    const found = refElement(ref);
    if (found.error) return JSON.stringify({ok:false, error: found.error});
    const input = fileInputFor(found.el);
    if (!input) return JSON.stringify({ok:false, error:"No file upload field at that ref."});
    const dt = new DataTransfer();
    for (const f of files) {
      const raw = atob(f.data);
      const bytes = new Uint8Array(raw.length);
      for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
      dt.items.add(new File([bytes], f.name, {type: f.type || "application/octet-stream", lastModified: Date.now()}));
    }
    input.files = dt.files;
    input.dispatchEvent(new Event("input", {bubbles:true, composed:true}));
    input.dispatchEvent(new Event("change", {bubbles:true, composed:true}));
    flash(found.el);
    return JSON.stringify({ok:true, target: describe(found.el), files: Array.from(input.files).map((f) => f.name)});
    """

    /// Focuses `ref` (if given) before real key presses, and reports the focused control.
    static func focus(ref: String) -> String {
        """
        (() => {
        \(AgentPageScript.prelude)
        const ref = \(js(ref));
        let el = null;
        if (ref) {
          const found = refElement(ref);
          if (found.error) return JSON.stringify({ok:false, error: found.error});
          el = found.el;
          if (isHumanCheck(el)) return JSON.stringify({ok:false, error:"That is a human check (CAPTCHA). Ask the person to solve it, then read the page again."});
          if (el.focus) el.focus();
          flash(el);
        }
        const active = document.activeElement;
        const secret = active && active !== document.body && isSecret(active);
        const editable = !!active && (active.isContentEditable || active.tagName === "TEXTAREA" || (active.tagName === "INPUT" && !/^(button|submit|reset|checkbox|radio|range|file|color|image)$/i.test(active.type)));
        return JSON.stringify({ok:true, focused: active && active !== document.body ? describe(active) : "page", secret: !!secret, editable});
        })()
        """
    }

    /// A key with modifiers as page events only (browser shortcuts never reach the browser).
    /// Returns whether the page cancelled it, so a native edit command runs only when it didn't.
    static func comboEvent(key: String, code: String, meta: Bool, ctrl: Bool, alt: Bool, shift: Bool) -> String {
        """
        (() => {
        const target = document.activeElement || document.body;
        const init = {key: \(js(key)), code: \(js(code)), metaKey: \(meta), ctrlKey: \(ctrl), altKey: \(alt), shiftKey: \(shift), bubbles: true, cancelable: true, composed: true};
        const go = target.dispatchEvent(new KeyboardEvent("keydown", init));
        target.dispatchEvent(new KeyboardEvent("keyup", init));
        return JSON.stringify({ok:true, cancelled: !go});
        })()
        """
    }
}
