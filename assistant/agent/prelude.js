// Passwords, one-time codes and card details: the person types those, and their values stay in the page.
function isSecret(el) {
  const type = (el.getAttribute("type") || "").toLowerCase();
  if (type === "password") return true;
  const ac = (el.getAttribute("autocomplete") || "").toLowerCase();
  if (/password|one-time-code|cc-/.test(ac)) return true;
  const id = ((el.getAttribute("name") || "") + " " + (el.id || "")).toLowerCase();
  return /card.?num|cc.?num|\bcvc|\bcvv|\bcsc\b|security.?code|card.?code|exp.?date|cc.?exp/.test(id);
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
  return String(value || "").replace(/\s+/g, " ").trim();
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
    cls = "." + el.className.trim().split(/\s+/).slice(0, 2).join(".");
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
  const text = String(raw || "").trim().replace(/^\[|\]$/g, "");
  const m = /^(?:ref_?|e)?(\d+)$/i.exec(text);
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
  if (/captcha|turnstile|challenges\.cloudflare\.com/.test(String(location.href).toLowerCase())) return true;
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
