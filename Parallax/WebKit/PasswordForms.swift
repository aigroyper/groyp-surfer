import Foundation
import WebKit

/// The password manager's page script: finds sign-in, sign-up and change-password forms, says when
/// the person clicks into a login field, sends what they submitted, and fills what they choose.
///
/// - It runs in a content world of its own (`world`), never the page's. The page can't see its
///   variables, call its fill function, or post to its message handler, which exists only there.
/// - It runs in the main frame and in frames of the same origin as the main frame. A frame from
///   another origin returns at once.
/// - Only the person's own events count (`isTrusted`): a click into a field, Tab or ↓ into it, a
///   submit, Enter, or a click on a button. A page can't fake a submission to get something saved,
///   and a password counts only if the person typed it or the browser filled it.
/// - Every message carries the frame's origin; `accepts` drops one whose claim doesn't match the
///   frame WebKit says sent it.
/// - It never fills by itself. `fill` and `generate` run only when the person picks a login or a
///   generated password, and refuse if the frame's origin isn't the one the login was chosen for.
enum PasswordForms {
    static let worldName = "parallax.passwords"
    static let world = WKContentWorld.world(name: worldName)
    static let handlerName = "parallaxPasswords"

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)
    }

    // MARK: Messages

    enum FieldKind: String, Equatable {
        /// The username or email of a sign-in form.
        case username
        /// The current password of a sign-in or change-password form.
        case password
        /// A new password: sign-up, or the new one on a change-password form.
        case new
    }

    struct Field: Equatable {
        var id: String
        var kind: FieldKind
        /// In the main frame's viewport, CSS pixels. Nil when it can't be worked out.
        var rect: CGRect?
        var minLength = 0
        var maxLength = 0
    }

    enum Message: Equatable {
        /// The person clicked, tabbed or pressed ↓ into a login field.
        case field(Field)
        /// The person right-clicked a login field.
        case context(Field)
        /// The field the list is shown for moved (the page scrolled).
        case move(CGRect?)
        /// Close the list: the person typed, pressed Esc, or left the field.
        case dismiss
        /// The person submitted a form with a password, or typed one and left the page.
        case pending(username: String, password: String, previous: String, kind: PasswordCandidate.Kind)
        /// The submission went through: the page moved on or the form went away.
        case confirm
        /// A username-only sign-in step was submitted.
        case username(String)
    }

    /// Reads a message body. Returns the origin the script claims and the message.
    static func parse(_ body: Any) -> (origin: String, message: Message)? {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String,
              let origin = dict["origin"] as? String else { return nil }
        func text(_ key: String, limit: Int = 4096) -> String? {
            guard let value = dict[key] as? String, value.count <= limit else { return nil }
            return value
        }
        func field() -> Field? {
            guard let id = text("id", limit: 32), let kind = (dict["kind"] as? String).flatMap(FieldKind.init(rawValue:)) else { return nil }
            return Field(id: id, kind: kind, rect: rect(dict["rect"]),
                         minLength: max(0, (dict["minLength"] as? NSNumber)?.intValue ?? 0),
                         maxLength: max(0, (dict["maxLength"] as? NSNumber)?.intValue ?? 0))
        }
        switch type {
        case "field": return field().map { (origin, .field($0)) }
        case "context": return field().map { (origin, .context($0)) }
        case "move": return (origin, .move(rect(dict["rect"])))
        case "dismiss", "blur": return (origin, .dismiss)
        case "confirm": return (origin, .confirm)
        case "username":
            guard let value = text("value", limit: 512), !value.isEmpty else { return nil }
            return (origin, .username(value))
        case "pending":
            guard let password = text("password", limit: 1024), !password.isEmpty,
                  let kind = (dict["kind"] as? String).flatMap(PasswordCandidate.Kind.init(rawValue:)) else { return nil }
            return (origin, .pending(username: text("username", limit: 512) ?? "", password: password,
                                     previous: text("previous", limit: 1024) ?? "", kind: kind))
        default: return nil
        }
    }

    private static func rect(_ value: Any?) -> CGRect? {
        guard let r = value as? [String: Any],
              let x = (r["x"] as? NSNumber)?.doubleValue, let y = (r["y"] as? NSNumber)?.doubleValue,
              let w = (r["width"] as? NSNumber)?.doubleValue, let h = (r["height"] as? NSNumber)?.doubleValue,
              [x, y, w, h].allSatisfy(\.isFinite), w >= 0, h >= 0 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Whether a message may be acted on: the origin it claims must be the origin of the frame
    /// WebKit says sent it, and a subframe must be on the main frame's origin.
    static func accepts(claimed: String, frame: LoginOrigin?, isMainFrame: Bool, page: LoginOrigin?) -> Bool {
        guard let frame, claimed == frame.description else { return false }
        return isMainFrame || frame == page
    }

    static func origin(of security: WKSecurityOrigin) -> LoginOrigin? {
        LoginOrigin(scheme: security.protocol, host: security.host, port: security.port)
    }

    // MARK: Script

    static let pageSource = #"""
    (() => {
      'use strict';
      if (window.top !== window) {
        try { if (window.top.location.origin !== location.origin) return; } catch (e) { return; }
      }
      const handler = window.webkit && webkit.messageHandlers && webkit.messageHandlers.parallaxPasswords;
      if (!handler || window.__parallaxPasswords) return;
      const post = (m) => { m.origin = location.origin; try { handler.postMessage(m); } catch (e) {} };

      const seenPassword = new WeakSet();
      const typed = new WeakSet();
      const filled = new WeakMap();
      const ids = new WeakMap();
      const byId = new Map();
      let nextId = 1;
      const idOf = (el) => {
        let id = ids.get(el);
        if (!id) { id = 'f' + (nextId++); ids.set(el, id); byId.set(id, new WeakRef(el)); }
        return id;
      };
      const fromId = (id) => { const ref = id && byId.get(id); return ref ? ref.deref() : null; };

      const isInput = (el) => el instanceof HTMLInputElement;
      const acOf = (el) => (el.getAttribute('autocomplete') || '').toLowerCase();
      const note = (el) => { if (isInput(el) && el.type === 'password') seenPassword.add(el); };
      const isPassword = (el) => isInput(el) && (el.type === 'password' || seenPassword.has(el));
      const textTypes = new Set(['text', 'email', 'tel', 'url']);
      const isTextLike = (el) => isInput(el) && textTypes.has(el.type) && !seenPassword.has(el);
      const visible = (el) => {
        if (!el || !el.isConnected || el.disabled) return false;
        const r = el.getBoundingClientRect();
        if (r.width < 2 || r.height < 2) return false;
        const s = getComputedStyle(el);
        return s.visibility !== 'hidden' && s.display !== 'none' && parseFloat(s.opacity || '1') > 0.05;
      };
      const deep = (e) => (e.composedPath && e.composedPath()[0]) || e.target;
      const scopeOf = (el) => (el && el.form) || document;
      const fieldsOf = (scope) => scope === document
        ? Array.from(document.querySelectorAll('input')).filter((el) => !el.form)
        : Array.from(scope.elements).filter(isInput);
      const passwordsIn = (scope) => {
        const all = fieldsOf(scope);
        all.forEach(note);
        return all.filter((el) => isPassword(el) && (visible(el) || el.value));
      };
      const hint = (el) => [el.name, el.id, el.getAttribute('placeholder'), el.getAttribute('aria-label'),
        (el.labels && el.labels[0] && el.labels[0].textContent) || ''].join(' ').toLowerCase();
      const CONFIRM = /confirm|repeat|retype|again|verify|re-?enter/;
      const NEW = /new|create|choose|sign.?up|register/;
      const CURRENT = /current|old|existing/;
      const USER = /user|e-?mail|login|account|identifier|phone|member/;

      const passwordRole = (el, list) => {
        const ac = acOf(el);
        if (ac.includes('new-password')) return 'new';
        if (ac.includes('current-password')) return 'current';
        const h = hint(el);
        if (CURRENT.test(h)) return 'current';
        if (CONFIRM.test(h) || NEW.test(h)) return 'new';
        if (list.length >= 3) return list.indexOf(el) === 0 ? 'current' : 'new';
        if (list.length === 2) {
          const other = list[0] === el ? list[1] : list[0];
          const oac = acOf(other), oh = hint(other);
          if (oac.includes('current-password') || CURRENT.test(oh) || CONFIRM.test(oh)) return 'new';
          if (oac.includes('new-password') || NEW.test(oh)) return 'current';
          return 'new';
        }
        const form = el.form;
        const fh = form ? [form.id, form.name, form.getAttribute('action'), form.className].join(' ').toLowerCase() : '';
        if (/sign.?up|register|registration|create.?account|join|enrol/.test(fh + ' ' + location.pathname.toLowerCase())) return 'new';
        return 'current';
      };

      const usernameFor = (scope, pw) => {
        const before = fieldsOf(scope).filter((el) => isTextLike(el) &&
          (!pw || (el.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING)));
        const byAc = before.filter((el) => /\b(username|email)\b/.test(acOf(el)) && (visible(el) || el.value));
        if (byAc.length) return byAc[byAc.length - 1];
        const shown = before.filter(visible);
        for (let i = shown.length - 1; i >= 0; i--) {
          const el = shown[i];
          if (el.type === 'email' || USER.test(hint(el))) return el;
        }
        return shown.length ? shown[shown.length - 1] : null;
      };

      const usernameAlone = (el) => {
        if (!isTextLike(el) || /one-time-code|cc-|search/.test(acOf(el) + ' ' + hint(el))) return false;
        const ac = acOf(el);
        if (!(/\b(username|email)\b/.test(ac) || el.type === 'email' || USER.test(hint(el)))) return false;
        return fieldsOf(scopeOf(el)).filter((f) => isTextLike(f) && visible(f)).length <= 2;
      };

      const kindOf = (el) => {
        if (!isInput(el) || el.readOnly || el.disabled) return null;
        note(el);
        const scope = scopeOf(el);
        const pws = passwordsIn(scope);
        if (isPassword(el)) {
          const list = pws.includes(el) ? pws : pws.concat([el]);
          return passwordRole(el, list) === 'new' ? 'new' : 'password';
        }
        if (!isTextLike(el) || /one-time-code|cc-/.test(acOf(el))) return null;
        if (pws.length) {
          if (usernameFor(scope, pws[0]) !== el) return null;
          // The username of a sign-up form takes no saved login.
          return pws.every((p) => passwordRole(p, pws) === 'new') ? null : 'username';
        }
        return usernameAlone(el) ? 'username' : null;
      };

      const rectOf = (el) => {
        const r = el.getBoundingClientRect();
        let x = r.left, y = r.top;
        try {
          let w = window;
          while (w !== w.top) {
            const fe = w.frameElement;
            if (!fe) return null;
            const fr = fe.getBoundingClientRect();
            x += fr.left + fe.clientLeft; y += fr.top + fe.clientTop;
            w = w.parent;
          }
        } catch (e) { return null; }
        return { x, y, width: r.width, height: r.height };
      };

      const describe = (el, kind) => ({
        id: idOf(el), kind, rect: rectOf(el),
        minLength: el.minLength > 0 ? el.minLength : 0, maxLength: el.maxLength > 0 ? el.maxLength : 0
      });

      let offered = null;
      const offer = (el) => {
        const kind = kindOf(el);
        if (!kind) return;
        offered = el;
        post(Object.assign({ type: 'field' }, describe(el, kind)));
      };
      const withdraw = () => { if (offered) { offered = null; post({ type: 'dismiss' }); } };

      // What the person sent. Null unless a password in the form was typed by them or filled by the browser.
      const capture = (scope) => {
        const pws = passwordsIn(scope).filter((el) => el.value);
        if (!pws.length) return null;
        if (!pws.some((el) => typed.has(el) || filled.get(el) === el.value)) return null;
        const roles = pws.map((el) => passwordRole(el, pws));
        let current = '', next = '';
        const news = [];
        pws.forEach((el, i) => {
          if (roles[i] === 'current' && !current) current = el.value;
          if (roles[i] === 'new') { news.push(el.value); if (!next) next = el.value; }
        });
        if (pws.length === 2 && !pws.some((el) => /password/.test(acOf(el))) && roles[0] === roles[1]) {
          if (pws[0].value === pws[1].value) { current = ''; next = pws[0].value; news.length = 0; }
          else { current = pws[0].value; next = pws[1].value; news.length = 0; }
        }
        if (news.length >= 2 && news.some((v) => v !== news[0])) return null;
        const kind = next && current ? 'change' : (next ? 'signup' : 'login');
        const user = usernameFor(scope, pws[0]);
        return { username: user ? user.value.trim() : '', password: next || current, previous: kind === 'change' ? current : '', kind };
      };

      let pending = null;
      let watch = 0;
      const startWatch = () => {
        const href = location.href;
        const started = Date.now();
        clearInterval(watch);
        watch = setInterval(() => {
          if (!pending) { clearInterval(watch); return; }
          const gone = !visible(pending.field);
          const moved = location.href !== href;
          // A form drawn again with an error is a failed sign-in, not a gone form.
          const again = Array.from(document.querySelectorAll('input[type=password]')).some(visible);
          if (moved || (gone && !again)) {
            clearInterval(watch);
            pending = null;
            post({ type: 'confirm' });
          } else if (Date.now() - started > 20000) {
            clearInterval(watch);
          }
        }, 400);
      };

      const attempt = (scope) => {
        const creds = capture(scope);
        if (creds) {
          pending = { field: passwordsIn(scope).find((el) => el.value) };
          post(Object.assign({ type: 'pending' }, creds));
          startWatch();
          return;
        }
        if (passwordsIn(scope).length) return;
        const user = fieldsOf(scope).find((el) => usernameAlone(el) && el.value.trim() && (typed.has(el) || filled.has(el)));
        if (user) post({ type: 'username', value: user.value.trim() });
      };

      addEventListener('click', (e) => {
        if (!e.isTrusted) return;
        const el = deep(e);
        if (!(el instanceof Element)) return;
        if (isInput(el) && !['submit', 'button', 'image', 'reset', 'checkbox', 'radio'].includes(el.type)) { offer(el); return; }
        const button = el.closest('button, input[type=submit], input[type=button], input[type=image], [role=button]');
        if (!button) return;
        attempt(button.form || (button.closest('form')) || document);
      }, true);

      addEventListener('keydown', (e) => {
        if (!e.isTrusted) return;
        const el = deep(e);
        if (!isInput(el)) return;
        if (e.key === 'ArrowDown' && !e.altKey && !e.metaKey && !e.ctrlKey) offer(el);
        else if (e.key === 'Escape') withdraw();
        else if (e.key === 'Enter') attempt(scopeOf(el));
      }, true);

      addEventListener('keyup', (e) => {
        if (!e.isTrusted || e.key !== 'Tab') return;
        const el = deep(e);
        if (isInput(el)) offer(el);
      }, true);

      addEventListener('contextmenu', (e) => {
        if (!e.isTrusted) return;
        const el = deep(e);
        if (!isInput(el)) return;
        const kind = kindOf(el);
        if (kind) post(Object.assign({ type: 'context' }, describe(el, kind)));
      }, true);

      addEventListener('input', (e) => {
        const el = deep(e);
        if (!isInput(el)) return;
        note(el);
        if (!e.isTrusted) return;
        typed.add(el);
        filled.delete(el);
        if (offered === el) withdraw();
      }, true);

      addEventListener('focusout', (e) => { if (offered && deep(e) === offered) withdraw(); }, true);

      let moveQueued = false;
      addEventListener('scroll', () => {
        if (!offered || moveQueued) return;
        moveQueued = true;
        requestAnimationFrame(() => { moveQueued = false; if (offered) post({ type: 'move', rect: rectOf(offered) }); });
      }, { capture: true, passive: true });

      addEventListener('submit', (e) => {
        if (!e.isTrusted) return;
        const form = deep(e);
        if (form instanceof HTMLFormElement) attempt(form);
      }, true);

      addEventListener('pagehide', () => {
        if (!pending) {
          const pw = Array.from(document.querySelectorAll('input')).find((el) => isPassword(el) && el.value && typed.has(el));
          const creds = pw && capture(scopeOf(pw));
          if (!creds) return;
          post(Object.assign({ type: 'pending' }, creds));
        }
        pending = null;
        post({ type: 'confirm' });
      }, true);

      const activeField = () => {
        let el = document.activeElement;
        while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
        return isInput(el) ? el : null;
      };

      const setValue = (el, value) => {
        el.focus();
        Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(el, value);
        el.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
        filled.set(el, value);
      };

      // The login field to fill: the focused one, else the page's first sign-in field.
      const loginField = () => {
        const el = activeField();
        if (el && kindOf(el) && kindOf(el) !== 'new') return el;
        const inputs = Array.from(document.querySelectorAll('input')).filter(visible);
        return inputs.find((f) => kindOf(f) === 'password') || inputs.find((f) => kindOf(f) === 'username') || null;
      };

      Object.defineProperty(window, '__parallaxPasswords', { value: Object.freeze({
        target() {
          const el = loginField();
          return el ? describe(el, kindOf(el)) : null;
        },
        fill(id, username, password, origin) {
          if (location.origin !== origin) return { ok: false, reason: 'origin' };
          let el = fromId(id);
          if (!el || !el.isConnected || !kindOf(el)) el = loginField();
          if (!el) return { ok: false, reason: 'field' };
          const scope = scopeOf(el);
          const pws = passwordsIn(scope);
          let user = null, targets = [];
          if (pws.length) {
            targets = pws.filter((p) => passwordRole(p, pws) !== 'new');
            if (!targets.length && isPassword(el)) targets = [el];
            user = usernameFor(scope, targets[0] || pws[0]);
          } else if (isTextLike(el)) {
            user = el;
          }
          let count = 0;
          if (user && username && !user.readOnly) { setValue(user, username); count++; }
          for (const p of targets) { if (!p.readOnly) { setValue(p, password); count++; } }
          el.focus();
          offered = null;
          return { ok: count > 0, filled: count, password: targets.length > 0 };
        },
        generate(id, password, origin) {
          if (location.origin !== origin) return { ok: false, reason: 'origin' };
          const el = fromId(id);
          if (!el || !el.isConnected || !isPassword(el)) return { ok: false, reason: 'field' };
          const pws = passwordsIn(scopeOf(el));
          const news = pws.filter((p) => passwordRole(p, pws) === 'new');
          const targets = news.includes(el) ? news : [el];
          targets.forEach((p) => setValue(p, password));
          el.focus();
          offered = null;
          return { ok: true, filled: targets.length };
        }
      }) });
    })();
    """#
}
