// Page tools for the assistant column, ported from Parallax WebKit's AgentPageScript.swift.
// Parallax runs this inside one function scope after prelude.js, in the agent's isolated world,
// then calls TOOLS[name](args) and sends JSON.stringify of the answer back to the browser.
// page_snapshot.js (globalThis.__pxAgent) is installed in the same world before this runs.

const HUMAN_CHECK = "That is a human check (CAPTCHA). Ask the person to solve it, then read the page again.";
const SECRET_FIELD = "This field takes a password, card detail or one-time code. Ask the person to type it.";

function viewCall(fn) {
  if (!globalThis.__pxAgent) return {ok: false, error: "The page view script is missing from this build."};
  return fn(globalThis.__pxAgent);
}

// Where this frame's viewport sits in its local root (the top of the frames
// this script can reach), for real input in a child frame.
function localRootOffset() {
  let x = 0, y = 0, w = window;
  try {
    while (w.frameElement) {
      const el = w.frameElement;
      const r = el.getBoundingClientRect();
      const st = el.ownerDocument.defaultView.getComputedStyle(el);
      x += r.left + el.clientLeft + (parseFloat(st.paddingLeft) || 0);
      y += r.top + el.clientTop + (parseFloat(st.paddingTop) || 0);
      w = w.parent;
    }
  } catch (e) { /* cross-origin parent: its own local root */ }
  return {x, y};
}

const TOOLS = {
  // prefix ("f3_") marks refs read in a child frame; frames carries what each child frame read,
  // keyed by its <iframe>'s ref here; raw returns nodes for the parent frame instead of text.
  tree(a) {
    return viewCall((px) => px.tree({filter: a.filter || "all", maxChars: a.maxChars || 12000, ref: a.ref || "",
                                     prefix: a.prefix || "", frames: a.frames || null, raw: !!a.raw}));
  },

  find(a) {
    return viewCall((px) => px.find({query: a.query || "", maxChars: a.maxChars || 12000, prefix: a.prefix || ""}));
  },

  frameSlots() {
    return viewCall((px) => px.frameSlots());
  },

  markdown(a) {
    return viewCall((px) => px.markdown({maxChars: a.maxChars || 12000, ref: a.ref || "", all: !!a.all, links: !!a.links}));
  },

  boxes() {
    return viewCall((px) => { px.tree({maxChars: 1000}); return px.boxes(); });
  },

  scroll(a) {
    const found = a.ref ? refElement(a.ref) : {el: null};
    if (found.error) return {ok: false, error: found.error};
    return doScroll({
      direction: a.direction || "down",
      amount: a.amount || "page",
      pixels: Number.isFinite(a.pixels) ? a.pixels : 800,
      to: a.to || "",
      refEl: found.el,
    });
  },

  click(a) {
    const ref = a.ref || "";
    const text = String(a.text || "").trim().toLowerCase();
    const mode = a.mode || "activate";
    let el = null;
    if (ref) {
      const found = refElement(ref);
      if (found.error) return {ok: false, error: found.error};
      el = found.el;
    }
    if (!el && a.selector) el = document.querySelector(a.selector);
    if (!el && text) {
      const all = [];
      const walk = (root) => {
        const nodes = root.querySelectorAll ? root.querySelectorAll("a, button, input, textarea, select, summary, [role=button], [role=link]") : [];
        for (const n of nodes) { if (n.shadowRoot) walk(n.shadowRoot); all.push(n); }
      };
      walk(document);
      el = all.find((n) => visible(n) && labelOf(n).toLowerCase().includes(text));
    }
    if (!el || !el.isConnected) return {ok: false, error: "not found"};
    if (mode === "scroll_into_view") {
      const moved = doScroll({amount: "into_view", direction: "down", refEl: el});
      moved.mode = mode;
      moved.ref = ref;
      moved.tag = el.tagName;
      return moved;
    }
    if (mode === "focus") {
      el.focus();
      flash(el);
      return {ok: true, mode, ref, target: describe(el), focused: el.ownerDocument.activeElement === el};
    }
    try { el.scrollIntoView({block: "center", inline: "center", behavior: "instant"}); }
    catch (e) { el.scrollIntoView({block: "center", inline: "center"}); }
    const target = describe(el);
    if (isHumanCheck(el)) return {ok: false, error: HUMAN_CHECK};
    if (el.tagName === "INPUT" && (el.type || "").toLowerCase() === "file") {
      return {ok: false, error: "That is a file field. Use upload_file with its ref."};
    }
    flash(el);
    pointerClick(el);
    return {ok: true, mode: "activate", ref: ref ? normalizeRef(ref) : "", target};
  },

  // Where to send real mouse events: the middle of a ref, scrolled into view. CSS pixels in
  // the viewport. Parallax sends the events through the browser, like a person's pointer.
  point(a) {
    const found = refElement(a.ref || "");
    if (found.error) return {ok: false, error: found.error};
    const el = found.el;
    if (isHumanCheck(el)) return {ok: false, error: HUMAN_CHECK};
    if (a.scroll !== false) {
      try { el.scrollIntoView({block: "center", inline: "center", behavior: "instant"}); }
      catch (e) { el.scrollIntoView({block: "center", inline: "center"}); }
    }
    const r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return {ok: false, error: "That control has no size on screen. read_page again."};
    flash(el);
    const root = localRootOffset();
    return {ok: true, x: r.left + r.width / 2, y: r.top + r.height / 2, target: describe(el), ref: normalizeRef(a.ref),
            vw: window.innerWidth || 0, vh: window.innerHeight || 0, rootX: root.x, rootY: root.y};
  },

  viewport() {
    return {ok: true, vw: window.innerWidth || 0, vh: window.innerHeight || 0};
  },

  // Focus a field before real key presses. Refuses secret fields.
  focus(a) {
    let el = null;
    if (a.ref) {
      const found = refElement(a.ref);
      if (found.error) return {ok: false, error: found.error};
      el = found.el;
      el.focus();
      flash(el);
    } else {
      el = deepActive();
    }
    if (el && el.getAttribute && isSecret(el)) return {ok: false, error: SECRET_FIELD};
    if (a.blur) blurEditing();
    const editing = !!el && (el.isContentEditable || el.tagName === "INPUT" || el.tagName === "TEXTAREA");
    return {ok: true, target: el && el !== document.body ? describe(el) : "page", editing};
  },

  select(a) {
    const found = refElement(a.ref || "");
    if (found.error) return {ok: false, error: found.error};
    const el = found.el;
    const want = String(a.value || "").trim().toLowerCase();
    const score = (text, val) => {
      const t = clean(text).toLowerCase(), v = String(val || "").toLowerCase();
      if (t === want || v === want) return 3;
      if (t.startsWith(want)) return 2;
      if (t.includes(want)) return 1;
      return 0;
    };
    flash(el);
    if (el.tagName === "INPUT" && (el.type === "radio" || el.type === "checkbox")) {
      if (isHumanCheck(el)) return {ok: false, error: HUMAN_CHECK};
      if (!el.checked) el.click();
      return {ok: true, ref: normalizeRef(a.ref), target: describe(el), selected: describe(el), checked: el.checked};
    }
    if (el.tagName === "SELECT") {
      let best = null, bestScore = 0;
      for (const o of el.options) {
        const s = score(o.text, o.value);
        if (s > bestScore) { best = o; bestScore = s; }
      }
      if (!best) return {ok: false, error: "No option matches. Options: " + Array.from(el.options).map((o) => clean(o.text)).slice(0, 30).join(" | ")};
      if (best.disabled) return {ok: false, error: "That option is disabled"};
      el.focus();
      el.value = best.value;
      best.selected = true;
      el.dispatchEvent(new Event("input", {bubbles: true}));
      el.dispatchEvent(new Event("change", {bubbles: true}));
      return {ok: true, ref: normalizeRef(a.ref), target: describe(el), selected: clean(best.text)};
    }
    const owner = el.getAttribute("aria-controls") || el.getAttribute("aria-owns");
    const scope = (owner && el.ownerDocument.getElementById(owner)) || el;
    const options = Array.from(scope.querySelectorAll("[role=option], option, li"));
    let best = null, bestScore = 0;
    for (const o of options) {
      const s = score(o.innerText || o.textContent, o.getAttribute("data-value") || o.getAttribute("value"));
      if (s > bestScore && visible(o)) { best = o; bestScore = s; }
    }
    if (!best) return {ok: false, closed: el.getAttribute("aria-expanded") === "false", error: "No visible option matches. Click the control to open it, read_page, then click the option's ref."};
    best.scrollIntoView({block: "nearest"});
    pointerClick(best);
    return {ok: true, ref: normalizeRef(a.ref), selected: clean(best.innerText || best.textContent).slice(0, 80)};
  },

  type(a) {
    const ref = a.ref || "";
    const text = String(a.text || "");
    const submit = !!a.submit;
    const clear = a.clear !== false;
    let el = null;
    if (ref) {
      const found = refElement(ref);
      if (found.error) return {ok: false, error: found.error};
      el = found.el;
    }
    if (!el) el = a.selector ? document.querySelector(a.selector) : deepActive();
    if (!el || el === document.body) return {ok: false, error: "No field. Pass the ref of a textbox from read_page."};
    if (el.getAttribute && isSecret(el)) return {ok: false, error: SECRET_FIELD};
    if (el.tagName === "SELECT") return {ok: false, error: "That is a dropdown. Use select_option with its ref."};
    if (isHumanCheck(el)) return {ok: false, error: HUMAN_CHECK};
    if (!("value" in el) && !el.isContentEditable) {
      const pick = "input, textarea, [contenteditable=true], [contenteditable=plaintext-only]";
      const inner = (el.querySelector && el.querySelector(pick)) || (el.shadowRoot && el.shadowRoot.querySelector(pick));
      if (inner) el = inner;
      if (isSecret(el)) return {ok: false, error: SECRET_FIELD};
    }
    el.focus();
    flash(el);
    const target = describe(el);
    const doc = el.ownerDocument || document;
    const win = doc.defaultView || window;
    if (el.isContentEditable) {
      const sel = win.getSelection();
      if (sel) { sel.selectAllChildren(el); if (!clear) sel.collapseToEnd(); }
      let done = false;
      try { done = text ? doc.execCommand("insertText", false, text) : (clear ? doc.execCommand("delete") : true); } catch (e) { done = false; }
      if (!done) {
        el.textContent = (clear ? "" : el.textContent) + text;
        el.dispatchEvent(new InputEvent("input", {bubbles: true, data: text, inputType: "insertText"}));
      }
    } else {
      const proto = el.tagName === "TEXTAREA" ? win.HTMLTextAreaElement.prototype : win.HTMLInputElement.prototype;
      const setter = Object.getOwnPropertyDescriptor(proto, "value")?.set;
      const next = clear ? text : String(el.value || "") + text;
      if (setter && ("value" in el)) setter.call(el, next);
      else if ("value" in el) el.value = next;
      else el.textContent = next;
      el.dispatchEvent(new Event("input", {bubbles: true}));
      el.dispatchEvent(new Event("change", {bubbles: true}));
    }
    if (submit) {
      const init = {key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true};
      const go = el.dispatchEvent(new KeyboardEvent("keydown", init));
      el.dispatchEvent(new KeyboardEvent("keypress", init));
      el.dispatchEvent(new KeyboardEvent("keyup", init));
      if (go && el.form) {
        if (el.form.requestSubmit) el.form.requestSubmit(); else el.form.submit();
      }
    }
    return {ok: true, ref: ref ? normalizeRef(ref) : "", target, value: el.isContentEditable ? "" : String(el.value || "").slice(0, 80)};
  },

  // Page-level key handling the browser's real key events don't do by themselves when nothing
  // is focused: scroll the feed for PageDown, Space, Home, End and arrows.
  scrollForKey(a) {
    let refNode = null;
    if (a.ref) {
      const found = refElement(a.ref);
      if (found.error) return {ok: false, error: found.error};
      refNode = found.el;
    }
    const moved = scrollForKey(normalizeKey(a.key || ""), refNode);
    return moved || {ok: true};
  },

  waitProbe(a) {
    const kind = a.kind || "ready";
    if (kind === "ready") return {ok: true, yes: document.readyState !== "loading"};
    if (kind === "text") return {ok: true, yes: (document.body ? document.body.innerText : "").includes(a.text || "")};
    if (kind === "url") return {ok: true, yes: String(location.href).includes(a.url || "")};
    if (kind === "ref") {
      const found = refElement(a.ref || "");
      return {ok: true, yes: !!(found.el && found.el.isConnected)};
    }
    return {ok: true, yes: false};
  },

  // upload_file: the file field behind a ref (the field itself, a label for it, or an upload
  // button wrapping one). A field the page hides is laid over the top-left corner for a moment,
  // so a real click (which a file chooser needs) can reach it. Answers the point to click.
  fileTarget(a) {
    const found = refElement(a.ref || "");
    if (found.error) return {ok: false, error: found.error};
    let el = found.el;
    const isFile = (n) => n && n.tagName === "INPUT" && (n.type || "").toLowerCase() === "file";
    let input = isFile(el) ? el : null;
    if (!input && el.tagName === "LABEL" && el.control && isFile(el.control)) input = el.control;
    if (!input && el.querySelector) input = el.querySelector("input[type=file]");
    if (!input && el.closest) {
      const label = el.closest("label");
      if (label && isFile(label.control)) input = label.control;
    }
    if (!input) {
      const near = el.parentElement && el.parentElement.querySelector("input[type=file]");
      if (near) input = near;
    }
    if (!input) return {ok: false, error: "That isn't a file field or an upload button. read_page and pass the ref of the upload control."};
    if (input.disabled) return {ok: false, error: "That file field is disabled."};
    globalThis.__pxUpload = {input, before: input.files ? input.files.length : 0, changed: false, style: input.getAttribute("style")};
    input.addEventListener("change", () => { if (globalThis.__pxUpload && globalThis.__pxUpload.input === input) globalThis.__pxUpload.changed = true; }, {once: true});
    input.addEventListener("cancel", () => { if (globalThis.__pxUpload && globalThis.__pxUpload.input === input) globalThis.__pxUpload.cancelled = true; }, {once: true});
    const r = input.getBoundingClientRect();
    const shown = r.width >= 4 && r.height >= 4 && r.top >= 0 && r.left >= 0 && r.bottom <= innerHeight && r.right <= innerWidth &&
      getComputedStyle(input).visibility !== "hidden";
    if (!shown) {
      input.style.setProperty("display", "block", "important");
      input.style.setProperty("position", "fixed", "important");
      input.style.setProperty("left", "0", "important");
      input.style.setProperty("top", "0", "important");
      input.style.setProperty("width", "40px", "important");
      input.style.setProperty("height", "40px", "important");
      input.style.setProperty("opacity", "0", "important");
      input.style.setProperty("visibility", "visible", "important");
      input.style.setProperty("z-index", "2147483647", "important");
      input.style.setProperty("pointer-events", "auto", "important");
      globalThis.__pxUpload.moved = true;
      const root = localRootOffset();
      return {ok: true, x: 20, y: 20, multiple: !!input.multiple, accept: input.accept || "", target: describe(el),
              vw: window.innerWidth || 0, rootX: root.x, rootY: root.y};
    }
    const root = localRootOffset();
    return {ok: true, x: r.left + r.width / 2, y: r.top + r.height / 2, multiple: !!input.multiple, accept: input.accept || "",
            target: describe(el), vw: window.innerWidth || 0, rootX: root.x, rootY: root.y};
  },

  // After the click: puts a moved field back, and reports what the person chose.
  fileResult(a) {
    const up = globalThis.__pxUpload;
    if (!up) return {ok: false, error: "No upload in progress."};
    if (up.moved && a.restore !== false) {
      if (up.style == null) up.input.removeAttribute("style"); else up.input.setAttribute("style", up.style);
      up.moved = false;
    }
    const files = Array.from(up.input.files || []);
    const done = up.changed || up.cancelled || !!a.final;
    const bytes = files.reduce((n, f) => n + (f.size || 0), 0);
    const out = {ok: true, done, changed: up.changed, cancelled: !!up.cancelled,
                 files: files.map((f) => f.name).slice(0, 25), bytes};
    if (done && a.final !== false) delete globalThis.__pxUpload;
    if (done && bytes > 25 * 1024 * 1024) {
      try { up.input.value = ""; up.input.dispatchEvent(new Event("change", {bubbles: true})); } catch (e) {}
      return {ok: false, error: "Those files are over 25 MB together, so Groyp Surfer took them back out of the field."};
    }
    return out;
  },

  selection() {
    const sel = window.getSelection ? String(window.getSelection() || "") : "";
    return {ok: true, text: sel.slice(0, 4000)};
  },
};
