import Foundation

/// Page scripts for the agent tools. They run in the isolated `parallax.agent` world.
/// Scrolling sets `scrollTop` on the feed, never a `PageDown` key into the focused field.
enum AgentPageScript {
    static func jsString(_ string: String) -> String {
        (try? String(data: JSONSerialization.data(withJSONObject: [string]), encoding: .utf8))
            .map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    static var snapshot: String { "(() => {\n\(prelude)\n\(snapshotBody)\n})()" }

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
          return JSON.stringify({ok:true, mode, ref, tag: el.tagName, focused: el.ownerDocument.activeElement === el});
        }
        try { el.scrollIntoView({block:"center", inline:"center", behavior:"instant"}); }
        catch (e) { el.scrollIntoView({block:"center", inline:"center"}); }
        el.click();
        return JSON.stringify({ok:true, mode:"activate", ref, tag: el.tagName, text: (el.innerText || el.value || "").slice(0, 120)});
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
            let el = refNode || document.activeElement || document.body;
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
    private static let prelude = """
    function isSecret(el) {
      const type = (el.getAttribute("type") || "").toLowerCase();
      if (type === "password") return true;
      const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
      return ac.indexOf("password") !== -1;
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
    function refElement(ref) {
      const el = globalThis.__pxRefs && globalThis.__pxRefs.get(ref);
      if (!el) return {error: "ref expired, read the page again"};
      if (!el.isConnected) return {error: "not found"};
      return {el};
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

    private static let snapshotBody = """
    const frames = [];
    const docs = [];
    const pushFrame = (id, url, sameOrigin, doc) => {
      frames.push({id, url: url || "", sameOrigin});
      if (sameOrigin && doc) docs.push({id, doc});
    };
    pushFrame("f0", location.href, true, document);
    for (const frame of document.querySelectorAll("iframe, frame")) {
      let same = false;
      let url = frame.src || "";
      let doc = null;
      try {
        doc = frame.contentDocument;
        same = !!doc;
        if (same && frame.contentWindow) url = frame.contentWindow.location.href;
      } catch (e) { same = false; doc = null; }
      pushFrame("f" + frames.length, url, same, doc);
    }
    const all = [];
    const walk = (root, frameId) => {
      const list = root.querySelectorAll ? root.querySelectorAll("*") : [];
      for (const el of list) {
        if (el.shadowRoot) walk(el.shadowRoot, frameId);
        if (interesting(el) && visible(el)) all.push({el, frameId});
      }
    };
    for (const item of docs) walk(item.doc, item.id);
    const ranked = all.map((item) => ({
      item,
      inView: inView(item.el),
      chrome: isChrome(item.el),
      y: item.el.getBoundingClientRect().top
    }));
    const mainIn = ranked.filter((row) => row.inView && !row.chrome);
    const below = ranked.filter((row) => !row.inView && !row.chrome && row.y >= 0);
    const above = ranked.filter((row) => !row.inView && !row.chrome && row.y < 0);
    const chrome = ranked.filter((row) => row.chrome);
    const chromeCapped = chrome.slice(0, 24);
    const room = Math.max(0, 160 - chromeCapped.length);
    const mainCapped = mainIn.slice(0, Math.min(room, 120));
    const rest = room - mainCapped.length;
    const belowCapped = below.slice(0, Math.min(40, rest));
    const aboveCapped = above.slice(0, Math.max(0, rest - belowCapped.length));
    const chosen = mainCapped.concat(belowCapped, aboveCapped, chromeCapped);
    if (!globalThis.__pxRefs) globalThis.__pxRefs = new Map();
    globalThis.__pxRefs.clear();
    const elements = [];
    const cardMap = new Map();
    const cards = [];
    for (const row of chosen) {
      const el = row.item.el;
      const id = "e" + (elements.length + 1);
      globalThis.__pxRefs.set(id, el);
      const entry = {
        id,
        frame: row.item.frameId,
        role: roleOf(el),
        kind: roleOf(el),
        label: labelOf(el),
        inView: row.inView,
        box: boxOf(el),
        disabled: !!(el.disabled || el.getAttribute("aria-disabled") === "true"),
        focused: el === el.ownerDocument.activeElement,
        chrome: row.chrome
      };
      const card = cardInfo(el);
      if (card) {
        let group = cardMap.get(card.node);
        if (!group) {
          group = {id: "c" + (cards.length + 1), label: card.label, refs: []};
          cards.push(group);
          cardMap.set(card.node, group);
        }
        group.refs.push(id);
        entry.card = card.label;
      }
      elements.push(entry);
    }
    const text = docs.map((item) => (item.doc.body && item.doc.body.innerText) || "").join("\\n").slice(0, 12000);
    const scroller = findCandidates(pointStart(), "y")[0] || document.scrollingElement || document.documentElement;
    const vm = measure(scroller);
    const viewport = {
      scrollY: vm.top,
      scrollX: vm.left,
      width: window.innerWidth || 0,
      height: window.innerHeight || 0,
      maxScrollY: vm.maxY,
      maxScrollX: vm.maxX,
      scroller: vm.name
    };
    return JSON.stringify({
      title: document.title || "",
      url: location.href,
      currentURL: location.href,
      ready: document.readyState !== "loading",
      viewport,
      text,
      frames,
      elements,
      cards,
      truncated: chosen.length < ranked.length
    });
    """
}
