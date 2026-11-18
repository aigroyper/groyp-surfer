import Foundation

/// Page scripts for the agent tools. They run in the isolated `parallax.agent` world.
/// Scrolling sets `scrollTop` on the feed, never a `PageDown` key into the focused field.
enum AgentPageScript {
    static func jsString(_ string: String) -> String {
        (try? String(data: JSONSerialization.data(withJSONObject: [string]), encoding: .utf8))
            .map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// PageSnapshot.js: the accessibility-tree view, Markdown text, and ref boxes. It installs
    /// `globalThis.__pxAgent` once per document in the isolated world.
    static let pageViews: String = {
        guard let url = Bundle.main.url(forResource: "PageSnapshot", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return source
    }()

    private static func viewCall(_ call: String) -> String {
        """
        (() => {
        \(pageViews)
        if (!globalThis.__pxAgent) return JSON.stringify({ok:false, error:"The page view script is missing from this build."});
        return JSON.stringify(\(call));
        })()
        """
    }

    /// The accessibility tree. `filter` "interactive" keeps controls and headings only. `ref` reads one part.
    /// `prefix` ("f3_") marks refs read inside a child frame. `frames` is JSON from `AgentFrames`: what each
    /// child frame held, keyed by its <iframe>'s ref. `raw` returns nodes for a parent frame instead of text.
    static func tree(filter: String, maxChars: Int, ref: String, prefix: String = "", frames: String = "null", raw: Bool = false) -> String {
        viewCall("__pxAgent.tree({filter: \(jsString(filter)), maxChars: \(maxChars), ref: \(jsString(ref)), prefix: \(jsString(prefix)), frames: \(frames), raw: \(raw)})")
    }

    /// Tree lines that mention `query`, each with the lines just after it, from the whole page.
    static func find(query: String, maxChars: Int, prefix: String = "") -> String {
        viewCall("__pxAgent.find({query: \(jsString(query)), maxChars: \(maxChars), prefix: \(jsString(prefix))})")
    }

    /// The frame's <iframe> elements: ref, index in `window.frames`, address, box, and whether it is hidden.
    static var frameSlots: String {
        viewCall("__pxAgent.frameSlots()")
    }

    /// The page's text as Markdown: the main content, or everything with `all`.
    static func markdown(maxChars: Int, ref: String, all: Bool, links: Bool) -> String {
        viewCall("__pxAgent.markdown({maxChars: \(maxChars), ref: \(jsString(ref)), all: \(all), links: \(links)})")
    }

    /// On-screen boxes of every ref, after a tree read has handed refs out.
    static var boxes: String {
        viewCall("(__pxAgent.tree({maxChars: 1000}), __pxAgent.boxes())")
    }

    static func scroll(direction: String, amount: String, pixels: Double, ref: String, to: String) -> String {
        let px = pixels.isFinite ? pixels : 800
        return """
        (() => {
        \(prelude)
        const ref = \(jsString(ref));
        const found = ref ? refElement(ref) : {el: null};
        if (found.error) return JSON.stringify({ok:false, error: found.error});
        return JSON.stringify(doScroll({
          direction: \(jsString(direction)),
          amount: \(jsString(amount)),
          pixels: \(px),
          to: \(jsString(to)),
          refEl: found.el
        }));
        })()
        """
    }

    static func click(ref: String, selector: String, text: String, mode: String) -> String {
        """
        (() => {
        \(prelude)
        const ref = \(jsString(ref));
        const selector = \(jsString(selector));
        const text = \(jsString(text)).trim().toLowerCase();
        const mode = \(jsString(mode));
        let el = null;
        if (ref) {
          const found = refElement(ref);
          if (found.error) return JSON.stringify({ok:false, error: found.error});
          el = found.el;
        }
        if (!el && selector) el = document.querySelector(selector);
        if (!el && text) {
          const all = [];
          const walk = (root) => {
            const nodes = root.querySelectorAll ? root.querySelectorAll("a, button, input, textarea, select, summary, [role=button], [role=link]") : [];
            for (const n of nodes) { if (n.shadowRoot) walk(n.shadowRoot); all.push(n); }
          };
          walk(document);
          el = all.find((n) => visible(n) && labelOf(n).toLowerCase().includes(text));
        }
        if (!el || !el.isConnected) return JSON.stringify({ok:false, error:"not found"});
        if (mode === "scroll_into_view") {
          const moved = doScroll({amount:"into_view", direction:"down", refEl: el});
          moved.mode = mode;
          moved.ref = ref;
          moved.tag = el.tagName;
          return JSON.stringify(moved);
        }
        if (mode === "focus") {
          el.focus();
          flash(el);
          return JSON.stringify({ok:true, mode, ref, target: describe(el), focused: el.ownerDocument.activeElement === el});
        }
        try { el.scrollIntoView({block:"center", inline:"center", behavior:"instant"}); }
        catch (e) { el.scrollIntoView({block:"center", inline:"center"}); }
        const target = describe(el);
        if (isHumanCheck(el)) return JSON.stringify({ok:false, error:"That is a human check (CAPTCHA). Ask the person to solve it, then read the page again."});
        flash(el);
        pointerClick(el);
        return JSON.stringify({ok:true, mode:"activate", ref: ref ? normalizeRef(ref) : "", target});
        })()
        """
    }

    /// Picks an option in a <select> (or a listbox of role=option items) by its text or value.
    static func select(ref: String, value: String) -> String {
        """
        (() => {
        \(prelude)
        const found = refElement(\(jsString(ref)));
        if (found.error) return JSON.stringify({ok:false, error: found.error});
        const el = found.el;
        const want = \(jsString(value)).trim().toLowerCase();
        const score = (text, val) => {
          const t = clean(text).toLowerCase(), v = String(val || "").toLowerCase();
          if (t === want || v === want) return 3;
          if (t.startsWith(want)) return 2;
          if (t.includes(want)) return 1;
          return 0;
        };
        flash(el);
        // A radio button or checkbox: choosing it means checking it.
        if (el.tagName === "INPUT" && (el.type === "radio" || el.type === "checkbox")) {
          if (isHumanCheck(el)) return JSON.stringify({ok:false, error:"That is a human check (CAPTCHA). Ask the person to solve it, then read the page again."});
          if (!el.checked) el.click();
          return JSON.stringify({ok:true, ref: normalizeRef(\(jsString(ref))), target: describe(el), selected: describe(el), checked: el.checked});
        }
        if (el.tagName === "SELECT") {
          let best = null, bestScore = 0;
          for (const o of el.options) {
            const s = score(o.text, o.value);
            if (s > bestScore) { best = o; bestScore = s; }
          }
          if (!best) return JSON.stringify({ok:false, error:"No option matches. Options: " + Array.from(el.options).map((o) => clean(o.text)).slice(0, 30).join(" | ")});
          if (best.disabled) return JSON.stringify({ok:false, error:"That option is disabled"});
          el.focus();
          el.value = best.value;
          best.selected = true;
          el.dispatchEvent(new Event("input", {bubbles:true}));
          el.dispatchEvent(new Event("change", {bubbles:true}));
          return JSON.stringify({ok:true, ref: normalizeRef(\(jsString(ref))), target: describe(el), selected: clean(best.text)});
        }
        // A custom listbox: click the matching option inside it, or in the popup it controls.
        const owner = el.getAttribute("aria-controls") || el.getAttribute("aria-owns");
        const scope = (owner && el.ownerDocument.getElementById(owner)) || el;
        const options = Array.from(scope.querySelectorAll("[role=option], option, li"));
        let best = null, bestScore = 0;
        for (const o of options) {
          const s = score(o.innerText || o.textContent, o.getAttribute("data-value") || o.getAttribute("value"));
          if (s > bestScore && visible(o)) { best = o; bestScore = s; }
        }
        if (!best) return JSON.stringify({ok:false, closed: el.getAttribute("aria-expanded") === "false", error:"No visible option matches. Click the control to open it, read_page, then click the option's ref."});
        best.scrollIntoView({block:"nearest"});
        pointerClick(best);
        return JSON.stringify({ok:true, ref: normalizeRef(\(jsString(ref))), selected: clean(best.innerText || best.textContent).slice(0, 80)});
        })()
        """
    }

    static func type(ref: String, selector: String, text: String, submit: Bool, clear: Bool) -> String {
        """
        (() => {
        \(prelude)
        const ref = \(jsString(ref));
        const selector = \(jsString(selector));
        const text = \(jsString(text));
        const submit = \(submit ? "true" : "false");
        const clear = \(clear ? "true" : "false");
        let el = null;
        if (ref) {
          const found = refElement(ref);
          if (found.error) return JSON.stringify({ok:false, error: found.error});
          el = found.el;
        }
        if (!el) el = selector ? document.querySelector(selector) : deepActive();
        if (!el || el === document.body) return JSON.stringify({ok:false, error:"No field. Pass the ref of a textbox from read_page."});
        // Passwords, card details and one-time codes are typed by the person, never the assistant.
        if (el.getAttribute && isSecret(el)) {
          return JSON.stringify({ok:false, error:"This field takes a password, card detail or one-time code. Ask the person to type it."});
        }
        if (el.tagName === "SELECT") return JSON.stringify({ok:false, error:"That is a dropdown. Use select_option with its ref."});
        if (isHumanCheck(el)) return JSON.stringify({ok:false, error:"That is a human check (CAPTCHA). Ask the person to solve it, then read the page again."});
        // A wrapper (role=combobox div) holds the real input.
        if (!("value" in el) && !el.isContentEditable) {
          const pick = "input, textarea, [contenteditable=true], [contenteditable=plaintext-only]";
          const inner = (el.querySelector && el.querySelector(pick)) || (el.shadowRoot && el.shadowRoot.querySelector(pick));
          if (inner) el = inner;
          if (isSecret(el)) return JSON.stringify({ok:false, error:"This field takes a password, card detail or one-time code. Ask the person to type it."});
        }
        el.focus();
        flash(el);
        const target = describe(el);
        const doc = el.ownerDocument || document;
        const win = doc.defaultView || window;
        if (el.isContentEditable) {
          // Select what is there and insert over it, so editors (ProseMirror, Lexical, Draft) see a
          // normal edit through beforeinput instead of their DOM being swapped under them.
          const sel = win.getSelection();
          if (sel) { sel.selectAllChildren(el); if (!clear) sel.collapseToEnd(); }
          let done = false;
          try { done = text ? doc.execCommand("insertText", false, text) : (clear ? doc.execCommand("delete") : true); } catch (e) { done = false; }
          if (!done) {
            el.textContent = (clear ? "" : el.textContent) + text;
            el.dispatchEvent(new InputEvent("input", {bubbles:true, data: text, inputType: "insertText"}));
          }
        } else {
          const proto = el.tagName === "TEXTAREA" ? win.HTMLTextAreaElement.prototype : win.HTMLInputElement.prototype;
          const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
          const next = clear ? text : String(el.value || "") + text;
          if (setter && ("value" in el)) setter.call(el, next);
          else if ("value" in el) el.value = next;
          else el.textContent = next;
          el.dispatchEvent(new Event("input", {bubbles:true}));
          el.dispatchEvent(new Event("change", {bubbles:true}));
        }
        if (submit) {
          const init = {key:"Enter", code:"Enter", keyCode:13, which:13, bubbles:true, cancelable:true};
          const go = el.dispatchEvent(new KeyboardEvent("keydown", init));
          el.dispatchEvent(new KeyboardEvent("keypress", init));
          el.dispatchEvent(new KeyboardEvent("keyup", init));
          if (go && el.form) {
            if (el.form.requestSubmit) el.form.requestSubmit(); else el.form.submit();
          }
        }
        return JSON.stringify({ok:true, ref: ref ? normalizeRef(ref) : "", target, value: el.isContentEditable ? "" : String(el.value || "").slice(0, 80)});
        })()
        """
    }

    static func press(key: String, ref: String, target: String, repeatCount: Int) -> String {
        let times = min(max(repeatCount, 1), 20)
        return """
        (() => {
        \(prelude)
        const rawKey = \(jsString(key));
        const ref = \(jsString(ref));
        const targetMode = \(jsString(target));
        const times = \(times);
        const key = normalizeKey(rawKey);
        let refNode = null;
        if (ref) {
          const found = refElement(ref);
          if (found.error) return JSON.stringify({ok:false, error: found.error});
          refNode = found.el;
        }
        const mode = targetMode || (ref ? "ref" : "focused");
        let last = null;
        for (let i = 0; i < times; i++) {
          if (mode === "page") {
            blurEditing();
            const sink = (refNode && findCandidates(refNode, "y")[0]) || document.body || document.documentElement;
            dispatchKey(document, key);
            dispatchKey(window, key);
            if (sink) dispatchKey(sink, key);
            const moved = scrollForKey(key, refNode);
            if (moved) last = moved;
          } else {
            let el = refNode || deepActive() || document.body;
            if (el && el.focus) el.focus();
            dispatchKey(el, key);
          }
        }
        const body = {ok:true, key, ref, target: mode, repeat: times};
        if (last) {
          body.before = last.before;
          body.after = last.after;
          body.atTop = last.atTop;
          body.atBottom = last.atBottom;
          body.scroller = last.scroller;
        }
        return JSON.stringify(body);
        })()
        """
    }

    static func waitProbe(kind: String, text: String, ref: String, url: String) -> String {
        """
        (() => {
        \(prelude)
        const kind = \(jsString(kind));
        const text = \(jsString(text));
        const ref = \(jsString(ref));
        const url = \(jsString(url));
        if (kind === "ready") return document.readyState !== "loading" ? "yes" : "no";
        if (kind === "text") {
          const body = document.body ? document.body.innerText : "";
          return body.includes(text) ? "yes" : "no";
        }
        if (kind === "url") return String(location.href).includes(url) ? "yes" : "no";
        if (kind === "ref") {
          const found = refElement(ref);
          return found.el && found.el.isConnected ? "yes" : "no";
        }
        return "no";
        })()
        """
    }

    // Shared by every page script. `labelOf` keeps password values out of the snapshot.
    static let prelude = """
    // Passwords, one-time codes and card details: the person types those, and their values stay in the page.
    function isSecret(el) {
      const type = (el.getAttribute("type") || "").toLowerCase();
      if (type === "password") return true;
      const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
      if (/password|one-time-code|cc-/.test(ac)) return true;
      const id = ((el.getAttribute("name") || "") + " " + (el.id || "")).toLowerCase();
      return /card.?num|cc.?num|\\bcvc|\\bcvv|\\bcsc\\b|security.?code|card.?code|exp.?date|cc.?exp/.test(id);
    }
    // The focused element, inside shadow roots too.
    function deepActive() {
      let el = document.activeElement;
      while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
      return el;
    }
    // What a person's click sends: pointer and mouse down/up at the middle of the element, then click.
    // Custom dropdowns (React Select, MUI) open on mousedown and never see a bare click().
    function pointerClick(el) {
      const r = el.getBoundingClientRect();
      const init = {bubbles:true, cancelable:true, composed:true, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2, button:0};
      try {
        el.dispatchEvent(new PointerEvent("pointerdown", Object.assign({pointerId:1, pointerType:"mouse", isPrimary:true, buttons:1}, init)));
        el.dispatchEvent(new MouseEvent("mousedown", Object.assign({buttons:1}, init)));
        el.dispatchEvent(new PointerEvent("pointerup", Object.assign({pointerId:1, pointerType:"mouse", isPrimary:true, buttons:0}, init)));
        el.dispatchEvent(new MouseEvent("mouseup", Object.assign({buttons:0}, init)));
      } catch (e) { /* the click below still runs */ }
      if (el.isConnected) el.click();
    }
    function clean(value) {
      return String(value || "").replace(/\\s+/g, " ").trim();
    }
    function labelOf(el) {
      const aria = clean(el.getAttribute("aria-label"));
      const inner = clean(el.innerText);
      const bits = [];
      if (aria) bits.push(aria);
      if (inner && inner !== aria) bits.push(inner);
      const name = el.getAttribute("name");
      const placeholder = el.getAttribute("placeholder");
      if (name) bits.push(clean(name));
      if (placeholder) bits.push(clean(placeholder));
      if (!isSecret(el)) bits.push(el.value);
      const title = el.getAttribute("title");
      const alt = el.getAttribute("alt");
      if (title) bits.push(clean(title));
      if (alt) bits.push(clean(alt));
      if (isSecret(el)) return "password";
      const seen = new Set();
      const parts = [];
      for (const bit of bits) {
        const text = clean(bit);
        if (!text || seen.has(text)) continue;
        seen.add(text);
        parts.push(text);
      }
      return (parts.join(" ") || el.tagName).slice(0, 120);
    }
    function roleOf(el) {
      const role = (el.getAttribute("role") || "").toLowerCase();
      if (role) return role;
      const tag = el.tagName;
      if (tag === "A") return "link";
      if (tag === "BUTTON") return "button";
      if (tag === "TEXTAREA") return "textbox";
      if (tag === "SELECT") return "combobox";
      if (tag === "INPUT") {
        const type = (el.getAttribute("type") || "text").toLowerCase();
        if (type === "checkbox") return "checkbox";
        if (type === "radio") return "radio";
        if (type === "button" || type === "submit") return "button";
        return "textbox";
      }
      if (el.isContentEditable) return "textbox";
      return tag.toLowerCase();
    }
    function visible(el) {
      const r = el.getBoundingClientRect();
      if (r.width < 2 || r.height < 2) return false;
      const s = getComputedStyle(el);
      return s.visibility !== "hidden" && s.display !== "none";
    }
    function interesting(el) {
      const tag = el.tagName;
      if (tag === "A" || tag === "BUTTON" || tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || tag === "SUMMARY") return true;
      const role = (el.getAttribute("role") || "").toLowerCase();
      if (["button","link","textbox","searchbox","combobox","checkbox","radio","menuitem","tab","switch"].includes(role)) return true;
      return el.isContentEditable === true;
    }
    function parentOf(node) {
      if (!node) return null;
      if (node.parentElement) return node.parentElement;
      const root = node.getRootNode ? node.getRootNode() : null;
      return root && root.host ? root.host : null;
    }
    function inView(el) {
      const r = el.getBoundingClientRect();
      const vh = window.innerHeight || document.documentElement.clientHeight || 0;
      const vw = window.innerWidth || document.documentElement.clientWidth || 0;
      if (vh < 2 || vw < 2) return r.top < 800 && r.bottom > 0;
      return r.bottom > 0 && r.top < vh && r.right > 0 && r.left < vw;
    }
    function boxOf(el) {
      const r = el.getBoundingClientRect();
      return {x: Math.round(r.x), y: Math.round(r.y), w: Math.round(r.width), h: Math.round(r.height)};
    }
    function isChrome(el) {
      let node = el;
      while (node && node.nodeType === 1) {
        const role = (node.getAttribute("role") || "").toLowerCase();
        const tag = node.tagName;
        if (tag === "NAV" || tag === "HEADER" || tag === "FOOTER" || role === "navigation" || role === "banner" || role === "contentinfo" || role === "complementary") return true;
        node = parentOf(node);
      }
      const style = getComputedStyle(el);
      const r = el.getBoundingClientRect();
      const vh = window.innerHeight || 0;
      if ((style.position === "fixed" || style.position === "sticky") && r.height > 0 && r.height < 180 && (r.top < 88 || (vh > 0 && r.bottom > vh - 88))) return true;
      if (el.isContentEditable && vh > 0 && r.top > vh * 0.55) return true;
      return false;
    }
    function cardInfo(el) {
      let node = el;
      while (node && node.nodeType === 1) {
        const role = (node.getAttribute("role") || "").toLowerCase();
        if (node.tagName === "ARTICLE" || role === "article") {
          const heading = node.querySelector("a, h1, h2, h3");
          const raw = heading ? (heading.innerText || heading.getAttribute("aria-label") || "") : "";
          return {node, label: "article:" + clean(raw).slice(0, 48)};
        }
        node = parentOf(node);
      }
      return null;
    }
    function canScroll(el, axis) {
      if (!el || el.nodeType !== 1) return false;
      if (axis === "x") return el.scrollWidth > el.clientWidth + 2;
      return el.scrollHeight > el.clientHeight + 2;
    }
    function overflowValue(el, axis) {
      const style = getComputedStyle(el);
      return axis === "x" ? style.overflowX : style.overflowY;
    }
    function isScrollContainer(el, axis) {
      const value = overflowValue(el, axis);
      return value === "auto" || value === "scroll" || value === "overlay" || value === "hidden";
    }
    function findCandidates(start, axis) {
      const found = [];
      let node = start;
      const seen = new Set();
      while (node && !seen.has(node)) {
        seen.add(node);
        if (canScroll(node, axis)) found.push(node);
        node = parentOf(node);
      }
      const root = document.scrollingElement || document.documentElement;
      if (root && canScroll(root, axis) && found.indexOf(root) === -1) found.push(root);
      const containers = found.filter((el) => isScrollContainer(el, axis));
      return containers.length ? containers : found;
    }
    function scrollerName(el) {
      if (!el) return "window";
      const root = document.scrollingElement || document.documentElement;
      if (el === root || el === document.body || el === document.documentElement) return "window";
      const id = el.id ? "#" + el.id : "";
      let cls = "";
      if (typeof el.className === "string" && el.className.trim()) {
        cls = "." + el.className.trim().split(/\\s+/).slice(0, 2).join(".");
      }
      return (el.tagName || "div").toLowerCase() + id + cls;
    }
    function measure(el) {
      const top = el.scrollTop || 0;
      const left = el.scrollLeft || 0;
      const clientH = el.clientHeight || window.innerHeight || 0;
      const clientW = el.clientWidth || window.innerWidth || 0;
      return {
        top, left, clientH, clientW,
        maxY: Math.max(0, (el.scrollHeight || 0) - clientH),
        maxX: Math.max(0, (el.scrollWidth || 0) - clientW),
        name: scrollerName(el)
      };
    }
    function scrollReport(el, axis, beforeTop, beforeLeft) {
      const now = measure(el);
      const vertical = axis !== "x";
      const before = vertical ? beforeTop : beforeLeft;
      const after = vertical ? now.top : now.left;
      const atTop = vertical ? now.top <= 1 : now.left <= 1;
      const atBottom = vertical
        ? now.top + now.clientH >= (el.scrollHeight || 0) - 1
        : now.left + now.clientW >= (el.scrollWidth || 0) - 1;
      return {ok:true, before, after, atTop, atBottom, scroller: now.name};
    }
    function normalizeRef(raw) {
      const text = String(raw || "").trim().replace(/^\\[|\\]$/g, "");
      const m = /^(?:ref_?|e)?(\\d+)$/i.exec(text);
      return m ? "ref_" + m[1] : text;
    }
    function refElement(ref) {
      const id = normalizeRef(ref);
      const el = globalThis.__pxRefs && globalThis.__pxRefs.get(id);
      if (!el) return {error: "No " + id + " on this page now. Call read_page again for fresh refs."};
      if (!el.isConnected) return {error: "not found"};
      return {el};
    }
    // "button \"Add to cart\"": what the column's step line names.
    function describe(el) {
      const role = roleOf(el);
      const field = el.tagName === "INPUT" || el.tagName === "TEXTAREA" || el.tagName === "SELECT";
      const labels = el.labels && el.labels.length ? Array.from(el.labels).map((l) => l.innerText).join(" ") : "";
      const name = clean(el.getAttribute("aria-label") || labels || (field ? (el.getAttribute("placeholder") || el.getAttribute("title") || (el.type === "submit" || el.type === "button" ? el.value : "")) : (el.innerText || el.getAttribute("title") || ""))).slice(0, 60);
      return name ? role + ' "' + name.replace(/"/g, "'") + '"' : role;
    }
    // "I am human", "I'm not a robot", reCAPTCHA and friends: the person answers those, never the assistant.
    function isHumanCheck(el) {
      const text = (describe(el) + " " + (el.id || "") + " " + (typeof el.className === "string" ? el.className : "")).toLowerCase();
      if (/captcha|not a robot|i am human|i'm human|verify (that )?you are (a )?human|are you a robot|cf-turnstile|hcaptcha/.test(text)) return true;
      // Inside a challenge's own frame (reCAPTCHA, hCaptcha, Turnstile), every control is the check.
      if (/captcha|turnstile|challenges\\.cloudflare\\.com/.test(String(location.href).toLowerCase())) return true;
      const frame = el.closest && el.closest("iframe[src*='captcha'], [class*='captcha'], [id*='captcha']");
      return !!frame;
    }
    // A brief outline on the control being used, so the person can see what the assistant does.
    function flash(el) {
      try {
        const r = el.getBoundingClientRect();
        if (r.width < 1 || r.height < 1) return;
        const box = document.createElement("div");
        box.setAttribute("aria-hidden", "true");
        box.style.cssText = "position:fixed;z-index:2147483647;pointer-events:none;box-sizing:border-box;" +
          "border:2px solid #e8336d;background:rgba(232,51,109,0.10);transition:opacity .5s ease;" +
          "left:" + (r.left - 3) + "px;top:" + (r.top - 3) + "px;width:" + (r.width + 6) + "px;height:" + (r.height + 6) + "px";
        (document.body || document.documentElement).appendChild(box);
        setTimeout(() => { box.style.opacity = "0"; }, 700);
        setTimeout(() => { box.remove(); }, 1300);
      } catch (e) { /* drawing is optional */ }
    }
    function blurEditing() {
      const active = document.activeElement;
      if (!active || active === document.body || active === document.documentElement) return;
      const tag = active.tagName;
      if (active.isContentEditable || tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") active.blur();
    }
    function pointStart() {
      const x = (window.innerWidth || 0) / 2;
      const y = (window.innerHeight || 0) / 2;
      return document.elementFromPoint(x, y) || document.body || document.documentElement;
    }
    function doScroll(options) {
      const direction = options.direction || "down";
      const amount = options.amount || "page";
      const pixels = Number(options.pixels) || 800;
      const to = options.to || "";
      const refEl = options.refEl || null;
      const axis = (direction === "left" || direction === "right") ? "x" : "y";
      if (amount === "into_view") {
        if (!refEl) return {ok:false, error:"into_view needs a ref"};
        const list = findCandidates(refEl, "y");
        const scroller = list[0] || document.scrollingElement || document.documentElement;
        const before = measure(scroller);
        try { refEl.scrollIntoView({block:"center", inline:"nearest", behavior:"instant"}); }
        catch (e) { refEl.scrollIntoView({block:"center", inline:"nearest"}); }
        return scrollReport(scroller, "y", before.top, before.left);
      }
      const list = findCandidates(refEl || pointStart(), axis);
      if (!list.length) return {ok:false, error:"nothing to scroll", before:0, after:0, atTop:true, atBottom:true, scroller:"window"};
      const sign = (direction === "up" || direction === "left") ? -1 : 1;
      let report = null;
      for (const el of list) {
        const before = measure(el);
        const current = axis === "x" ? before.left : before.top;
        const max = axis === "x" ? before.maxX : before.maxY;
        const page = axis === "x" ? before.clientW : before.clientH;
        let next = current;
        if (to === "top") next = 0;
        else if (to === "bottom") next = max;
        else {
          let delta = page;
          if (amount === "half") delta = page / 2;
          else if (amount === "pixels") delta = Math.abs(pixels);
          if (!delta) delta = Math.abs(pixels) || 800;
          next = current + sign * delta;
        }
        if (axis === "x") el.scrollLeft = next;
        else el.scrollTop = next;
        const now = axis === "x" ? el.scrollLeft : el.scrollTop;
        report = scrollReport(el, axis, before.top, before.left);
        if (Math.abs(now - current) > 0.5 || Math.abs(next - current) < 1) return report;
      }
      return report;
    }
    function normalizeKey(raw) {
      const table = {
        "space": " ",
        "pagedown": "PageDown",
        "page down": "PageDown",
        "pageup": "PageUp",
        "page up": "PageUp",
        "home": "Home",
        "end": "End",
        "enter": "Enter",
        "escape": "Escape",
        "esc": "Escape",
        "tab": "Tab",
        "arrowdown": "ArrowDown",
        "arrowup": "ArrowUp",
        "arrowleft": "ArrowLeft",
        "arrowright": "ArrowRight"
      };
      const key = String(raw || "");
      return table[key.toLowerCase()] || key;
    }
    function codeFor(key) {
      if (key === " ") return "Space";
      if (/^[a-zA-Z]$/.test(key)) return "Key" + key.toUpperCase();
      if (/^[0-9]$/.test(key)) return "Digit" + key;
      return key;
    }
    function dispatchKey(target, key) {
      if (!target || !target.dispatchEvent) return;
      const init = {key, code: codeFor(key), bubbles: true, cancelable: true};
      target.dispatchEvent(new KeyboardEvent("keydown", init));
      target.dispatchEvent(new KeyboardEvent("keyup", init));
    }
    function scrollForKey(key, refNode) {
      const table = {
        "PageDown": {direction:"down", amount:"page"},
        "PageUp": {direction:"up", amount:"page"},
        " ": {direction:"down", amount:"page"},
        "Home": {to:"top", direction:"up"},
        "End": {to:"bottom", direction:"down"},
        "ArrowDown": {direction:"down", amount:"pixels", pixels: 80},
        "ArrowUp": {direction:"up", amount:"pixels", pixels: 80},
        "ArrowLeft": {direction:"left", amount:"pixels", pixels: 80},
        "ArrowRight": {direction:"right", amount:"pixels", pixels: 80}
      };
      const spec = table[key];
      if (!spec) return null;
      spec.refEl = refNode || null;
      return doScroll(spec);
    }
    """
}
