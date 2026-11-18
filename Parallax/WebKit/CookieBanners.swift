import WebKit

/// Settings ▸ Advanced security measures ▸ Reject cookie banners.
///
/// Answers cookie consent banners with "reject" (or "only necessary") and, when a banner has no
/// such button, hides it and gives the page its scrolling back. The rules for the common consent
/// platforms are bundled here; nothing is downloaded. A banner that isn't one of them is found by
/// its wording: a fixed box that talks about cookies or consent, with a button whose whole label
/// is a known "reject" phrase. The script never clicks anything that says accept or agree.
///
/// Runs in the isolated client world (pages can't see or tamper with it; the DOM and clicks are
/// shared) in every frame, because some platforms (Sourcepoint, TrustArc) put their buttons in
/// a frame from their own site. Known banners are hidden by a style sheet from the first paint,
/// so the page doesn't flash a banner that then disappears.
enum CookieBanners {
    /// One consent platform. `detect` finds its banner; `reject` buttons are tried in order;
    /// `open` reveals a second layer whose `reject` buttons are tried next; `uncheck` clears
    /// optional purposes before `save` when a platform has no reject-all button.
    struct Rule {
        let name: String
        let detect: String
        var shadow: String? = nil
        var reject: [String] = []
        var open: [String] = []
        var uncheck: String? = nil
        var save: [String] = []
        /// Hidden from the first paint, on every site: only selectors no other markup uses.
        var hide: [String] = []
        /// Classes a platform puts on `<html>`/`<body>` to stop the page scrolling.
        var lockClasses: [String] = []
    }

    static let rules: [Rule] = [
        Rule(name: "onetrust", detect: "#onetrust-banner-sdk, #onetrust-pc-sdk",
             reject: ["#onetrust-reject-all-handler", "#onetrust-pc-sdk .ot-pc-refuse-all-handler"],
             open: ["#onetrust-pc-btn-handler"],
             uncheck: "#onetrust-pc-sdk input[type=checkbox]:checked:not(:disabled)",
             save: ["#onetrust-pc-sdk .save-preference-btn-handler"],
             hide: ["#onetrust-consent-sdk", "#onetrust-banner-sdk", ".onetrust-pc-dark-filter"]),
        Rule(name: "cookiebot", detect: "#CybotCookiebotDialog",
             reject: ["#CybotCookiebotDialogBodyButtonDecline", "#CybotCookiebotDialogBodyLevelButtonLevelOptinDeclineAll",
                      "#CybotCookiebotDialog [data-cookiebanner=\"reject_button\"]"],
             hide: ["#CybotCookiebotDialog", "#CybotCookiebotDialogBodyUnderlay"],
             lockClasses: ["CybotCookiebotDialogActive"]),
        Rule(name: "didomi", detect: "#didomi-host, #didomi-notice",
             reject: ["#didomi-notice-disagree-button", ".didomi-continue-without-agreeing",
                      "#didomi-host button[aria-label*=\"Disagree\" i]", "#didomi-host .didomi-button-disagree"],
             hide: ["#didomi-host", "#didomi-popup", "#didomi-notice"],
             lockClasses: ["didomi-popup-open"]),
        Rule(name: "quantcast", detect: "#qc-cmp2-container, #qc-cmp2-ui",
             reject: ["#qc-cmp2-ui button[mode=\"secondary\"][aria-label*=\"disagree\" i]",
                      "#qc-cmp2-ui button[aria-label*=\"reject\" i]", "#qc-cmp2-ui button[aria-label*=\"do not\" i]"],
             hide: ["#qc-cmp2-container", ".qc-cmp2-container"],
             lockClasses: ["qc-cmp-showing"]),
        Rule(name: "trustarc", detect: "#truste-consent-track, #truste-consent-content, .truste_box_overlay",
             reject: ["#truste-consent-required", "#truste-consent-button-decline"],
             hide: ["#truste-consent-track", ".truste_overlay", ".truste_box_overlay"]),
        Rule(name: "trustarc-frame", detect: ".pdynamicbutton .required",
             reject: [".pdynamicbutton .required", ".rejectAll"]),
        Rule(name: "usercentrics", detect: "#usercentrics-root, #usercentrics-cmp-ui",
             shadow: "#usercentrics-root, #usercentrics-cmp-ui",
             reject: ["[data-testid=\"uc-deny-all-button\"]", "button.deny", "#deny"],
             hide: ["#usercentrics-root", "#usercentrics-cmp-ui"]),
        Rule(name: "sourcepoint", detect: "button[class*=\"sp_choice_type\"]",
             reject: ["button.sp_choice_type_REJECT_ALL", "button.sp_choice_type_13",
                      "button[title=\"Reject all\" i]", "button[title=\"Reject\" i]", "button[title=\"Alle ablehnen\" i]",
                      "button[title=\"Tout refuser\" i]"],
             hide: ["div[id^=\"sp_message_container\"]"],
             lockClasses: ["sp-message-open"]),
        Rule(name: "funding-choices", detect: ".fc-consent-root",
             reject: [".fc-cta-do-not-consent", ".fc-consent-root .fc-button.fc-cta-do-not-consent"],
             hide: [".fc-consent-root", ".fc-dialog-overlay"]),
        Rule(name: "iubenda", detect: "#iubenda-cs-banner",
             reject: [".iubenda-cs-reject-btn"], hide: ["#iubenda-cs-banner"],
             lockClasses: ["iubenda-cs-overlay"]),
        Rule(name: "complianz", detect: ".cmplz-cookiebanner",
             reject: [".cmplz-cookiebanner .cmplz-deny"], hide: [".cmplz-cookiebanner", ".cmplz-soft-cookiewall"]),
        Rule(name: "cookieyes", detect: ".cky-consent-container",
             reject: [".cky-btn-reject"], hide: [".cky-consent-container", ".cky-overlay"],
             lockClasses: ["cky-modal-open"]),
        Rule(name: "osano", detect: ".osano-cm-window",
             reject: [".osano-cm-denyAll", ".osano-cm-deny"], hide: [".osano-cm-dialog", ".osano-cm-window__dialog"]),
        Rule(name: "klaro", detect: ".klaro .cookie-notice, .klaro .cookie-modal",
             reject: [".klaro .cn-decline", ".klaro .cm-btn-decline"], hide: [".klaro .cookie-notice", ".klaro .cookie-modal"]),
        Rule(name: "termly", detect: "#termly-code-snippet-support [data-tid=\"banner-decline\"]",
             reject: ["[data-tid=\"banner-decline\"]"], hide: ["#termly-code-snippet-support"]),
        Rule(name: "axeptio", detect: "#axeptio_overlay",
             reject: ["#axeptio_btn_dismiss"], hide: ["#axeptio_overlay"]),
        Rule(name: "borlabs", detect: "#BorlabsCookieBox",
             reject: ["#BorlabsCookieBox ._brlbs-refuse-btn a", "#BorlabsCookieBox ._brlbs-refuse",
                      "#BorlabsCookieBox [data-cookie-refuse]"],
             hide: ["#BorlabsCookieBox"]),
        Rule(name: "consentmanager", detect: "#cmpbox",
             reject: ["#cmpbox .cmpboxbtnno", "#cmpbox a.cmpboxbtn.cmpboxbtnno"], hide: ["#cmpbox", "#cmpbox2"]),
        Rule(name: "cookiefirst", detect: ".cookiefirst-root",
             reject: ["[data-cookiefirst-action=\"reject\"]"], hide: [".cookiefirst-root"]),
        Rule(name: "civic", detect: "#ccc #ccc-notify, #ccc #ccc-module",
             reject: ["#ccc-reject-settings", "#ccc-notify-reject"]),
        Rule(name: "cookie-information", detect: "#coiOverlay",
             reject: ["#coiOverlay #declineButton", "#coiOverlay .coi-banner__decline"], hide: ["#coiOverlay"]),
        Rule(name: "shopify", detect: ".shopify-pc__banner__dialog",
             reject: ["#shopify-pc__banner__btn-decline"], hide: [".shopify-pc__banner__dialog"]),
        Rule(name: "cookie-script", detect: "#cookiescript_injected, .cookiescript_injected, #cookiescript_reject",
             reject: ["#cookiescript_reject"],
             hide: ["#cookiescript_injected", "#cookiescript_injected_wrapper", ".cookiescript_banner_container"]),
        Rule(name: "moove", detect: "#moove_gdpr_cookie_info_bar",
             reject: [".moove-gdpr-infobar-reject-btn"], hide: ["#moove_gdpr_cookie_info_bar"]),
        Rule(name: "cookie-notice", detect: "#cookie-notice #cn-refuse-cookie",
             reject: ["#cn-refuse-cookie"]),
        Rule(name: "evidon", detect: "#_evidon_banner",
             reject: ["#_evidon-decline-button"], hide: ["#_evidon_banner", "#_evidon-background"]),
        Rule(name: "wix", detect: "[data-hook=\"consent-banner-root\"]",
             reject: ["[data-hook=\"consent-banner-decline-button\"]"]),
        Rule(name: "amazon", detect: "#sp-cc",
             reject: ["#sp-cc-rejectall-link"]),
        Rule(name: "youtube", detect: "ytd-consent-bump-v2-lightbox, tp-yt-paper-dialog #content.ytd-consent-bump-v2-renderer",
             reject: ["ytd-consent-bump-v2-lightbox button[aria-label^=\"Reject\" i]"]),
        Rule(name: "google-consent", detect: "form[action*=\"consent.\"] button",
             reject: ["form[action*=\"consent.\"] button[aria-label^=\"Reject\" i]"]),
    ]

    /// The style sheet that hides known banners from the first paint, and lets pages they
    /// locked scroll again.
    static var hideCSS: String {
        let hide = rules.flatMap(\.hide).joined(separator: ",\n")
        let locks = rules.flatMap(\.lockClasses).flatMap { ["html.\($0)", "body.\($0)"] }.joined(separator: ",\n")
        return "\(hide) { display: none !important; }\n\(locks) { overflow: auto !important; position: static !important; }"
    }

    /// Phrases a whole button label may be (lowercased, punctuation dropped) to count as reject.
    /// Whole-label matches only, so "Accept all and reject later" never qualifies.
    static let rejectPhrases: [String] = [
        // English
        "reject", "reject all", "reject all cookies", "reject cookies", "reject optional cookies",
        "reject non-essential cookies", "reject non essential cookies", "reject additional cookies",
        "reject unnecessary cookies", "reject and close", "decline", "decline all", "decline cookies",
        "decline all cookies", "decline optional cookies", "deny", "deny all", "deny cookies", "refuse",
        "refuse all", "refuse cookies", "refuse non-essential cookies", "refuse non essential cookies",
        "disagree", "i disagree", "i do not agree", "do not accept", "dont accept", "don’t accept",
        "only necessary", "only necessary cookies", "necessary only", "necessary cookies only",
        "only essential", "only essential cookies", "essential only", "essential cookies only",
        "use necessary cookies only", "use essential cookies only", "only allow essential cookies",
        "only allow necessary cookies", "allow only necessary cookies", "allow only essential cookies",
        "allow necessary cookies only", "allow essential cookies only", "accept only necessary cookies",
        "accept only essential cookies", "accept necessary cookies only", "accept essential cookies only",
        "strictly necessary only", "continue without accepting", "continue without agreeing", "no thanks",
        "no, thanks", "opt out", "opt-out of all",
        // German
        "ablehnen", "alle ablehnen", "alles ablehnen", "cookies ablehnen", "nur notwendige",
        "nur notwendige cookies", "nur essenzielle", "nur essenzielle cookies", "nur erforderliche",
        "nur erforderliche cookies", "nur technisch notwendige cookies", "nicht einverstanden",
        "nur notwendige cookies akzeptieren", "nur essenzielle cookies akzeptieren", "weiter ohne einwilligung",
        // French
        "refuser", "tout refuser", "refuser tout", "refuser les cookies", "je refuse", "continuer sans accepter",
        "uniquement les cookies nécessaires", "nécessaires uniquement",
        // Spanish, Portuguese, Italian
        "rechazar", "rechazar todo", "rechazar todas", "rechazar cookies", "solo necesarias",
        "rejeitar", "rejeitar tudo", "rejeitar todos", "recusar", "recusar todos", "apenas necessários",
        "rifiuta", "rifiuta tutto", "rifiuta tutti", "solo necessari", "continua senza accettare",
        // Dutch, Nordic, Polish, others
        "weigeren", "alles weigeren", "alle weigeren", "alleen noodzakelijke", "alleen noodzakelijke cookies",
        "avvisa", "avvisa alla", "avböj", "avböj alla", "neka", "neka alla", "afvis", "afvis alle",
        "avslå", "avslå alle", "hylkää", "hylkää kaikki", "odrzuć", "odrzuć wszystkie", "odmítnout",
        "odmítnout vše", "elutasítás", "respinge", "respinge tot", "reddet", "tümünü reddet",
    ]

    /// Words that make a fixed box a cookie banner rather than some other dialog.
    static let bannerWords = "cookie|cookies|consent|gdpr|dsgvo|rgpd|datenschutz|einwilligung|kakor|evästeet|ciasteczk|galletas|biscotti|informativa"

    /// How a generic banner's "agree" button starts. A box needs one of these next to its reject
    /// button (or, to be hidden, instead of it) to count as a consent prompt, so a sticky header
    /// with a "Cookie settings" link is never touched.
    static let acceptPattern = "^(accept|i accept|agree|i agree|allow|ok|okay|got it|i understand|understood|continue|close|yes|akzeptieren|alle akzeptieren|zustimmen|einverstanden|verstanden|accepter|tout accepter|j’accepte|j'accepte|aceptar|acepto|accetta|accetto|aceitar|concordo|accepteren|akkoord|godkänn|acceptera|accepter alle|tillad|hyväksy|zaakceptuj|akceptuję|souhlasím|přijmout)"

    static var source: String {
        func json(_ value: Any) -> String {
            let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])) ?? Data("null".utf8)
            return String(decoding: data, as: UTF8.self)
        }
        let rulesJSON = json(rules.map { rule -> [String: Any] in
            var d: [String: Any] = ["name": rule.name, "detect": rule.detect, "reject": rule.reject,
                                    "open": rule.open, "save": rule.save, "hide": rule.hide]
            if let shadow = rule.shadow { d["shadow"] = shadow }
            if let uncheck = rule.uncheck { d["uncheck"] = uncheck }
            return d
        })
        return """
        (() => {
          if (window.__parallaxConsent) return;
          const state = window.__parallaxConsent = { clicked: [], hidden: [], done: false, ms: 0, runs: 0 };
          const RULES = \(rulesJSON);
          const PHRASES = new Set(\(json(rejectPhrases)));
          const ACCEPT = new RegExp(\(json(acceptPattern)));
          const BANNER = new RegExp('\\\\b(\(bannerWords))', 'i');
          const CSS = \(json(hideCSS));
          const top = window === window.top;
          const clicked = new WeakSet();
          const doneRules = new Set();
          let clicks = 0;

          const addStyle = () => {
            const root = document.head || document.documentElement;
            if (!root) return false;
            const style = document.createElement('style');
            style.textContent = CSS;
            root.appendChild(style);
            return true;
          };
          if (!addStyle()) document.addEventListener('readystatechange', addStyle, { once: true });

          // textContent, not innerText: no layout, so scanning every button on a big page stays cheap.
          const label = el => (el.textContent || el.value || el.getAttribute('aria-label') || '')
            .toLowerCase().replace(/[\\s\\u00a0]+/g, ' ').replace(/[.!?:;"“”«»()\\[\\]→›>✕×]/g, '').trim();
          const isReject = el => { const t = label(el); return t.length > 0 && t.length <= 60 && PHRASES.has(t); };
          // A link that goes somewhere else is never clicked: that would leave the page.
          const safeTarget = el => {
            if (el.tagName !== 'A') return true;
            const href = (el.getAttribute('href') || '').trim();
            return href === '' || href.startsWith('#') || href.toLowerCase().startsWith('javascript:') || el.getAttribute('role') === 'button';
          };
          const press = (el, why) => {
            if (!el || clicked.has(el) || clicks >= 8 || !safeTarget(el)) return false;
            clicked.add(el); clicks++;
            try { el.click(); } catch (e) { return false; }
            state.clicked.push(why);
            return true;
          };
          const roots = rule => {
            const list = [document];
            if (rule.shadow) document.querySelectorAll(rule.shadow).forEach(h => { if (h.shadowRoot) list.push(h.shadowRoot); });
            return list;
          };
          const q = (rule, sel) => { for (const r of roots(rule)) { try { const el = r.querySelector(sel); if (el) return el; } catch (e) {} } return null; };
          const buttonsIn = root => root.querySelectorAll('button, [role=button], a, input[type=button], input[type=submit]');

          const unlock = () => {
            for (const el of [document.documentElement, document.body]) {
              if (!el) continue;
              const cs = getComputedStyle(el);
              if (cs.overflow === 'hidden' || cs.overflowY === 'hidden') el.style.setProperty('overflow', 'auto', 'important');
              if (cs.position === 'fixed' && el === document.body) el.style.setProperty('position', 'static', 'important');
            }
          };

          const hideEl = el => {
            if (!el || !el.isConnected) return;
            el.style.setProperty('display', 'none', 'important');
            state.hidden.push((el.id ? '#' + el.id : (el.className && String(el.className).split(' ')[0]) || el.tagName.toLowerCase())
              + ': ' + (el.textContent || '').replace(/\\s+/g, ' ').trim().slice(0, 60));
          };
          // Some banners stay up after the answer (or animate out slowly): hide what's left.
          const hideIfStillShown = el => setTimeout(() => { if (el.isConnected && visible(el)) hideEl(el); }, 1500);

          const runRule = rule => {
            if (doneRules.has(rule.name)) return false;
            const banner = q(rule, rule.detect);
            if (!banner) return false;
            for (const sel of rule.reject) {
              const el = q(rule, sel);
              if (el && press(el, rule.name)) { doneRules.add(rule.name); hideIfStillShown(banner); return true; }
            }
            // The banner's own wording, for platforms whose button ids vary.
            const host = banner.closest('[id],[class]') || banner;
            for (const el of buttonsIn(host)) {
              if (isReject(el) && press(el, rule.name + ':text')) { doneRules.add(rule.name); hideIfStillShown(banner); return true; }
            }
            if (rule.uncheck && rule.save.length) {
              const boxes = [];
              for (const r of roots(rule)) { try { r.querySelectorAll(rule.uncheck).forEach(b => boxes.push(b)); } catch (e) {} }
              const save = rule.save.map(s => q(rule, s)).find(Boolean);
              if (save && boxes.length) {
                boxes.forEach(b => { b.click(); if (b.checked) { b.checked = false; b.dispatchEvent(new Event('change', { bubbles: true })); } });
                if (press(save, rule.name + ':save')) { doneRules.add(rule.name); hideIfStillShown(banner); return true; }
              }
            }
            for (const sel of rule.open) {
              const el = q(rule, sel);
              if (el && !clicked.has(el)) { press(el, rule.name + ':open'); return true; }
            }
            return false;
          };

          // A fixed or sticky box about cookies with a reject button: press it. Without one: hide it.
          let positions = new Map();
          const fixedAncestor = el => {
            const path = [];
            let found = null;
            for (let n = el, i = 0; n && n !== document.body && i < 10; n = n.parentElement, i++) {
              if (positions.has(n)) { found = positions.get(n); break; }
              path.push(n);
              const p = getComputedStyle(n).position;
              if (p === 'fixed' || p === 'sticky') { found = n; break; }
            }
            for (const n of path) positions.set(n, found);
            return found;
          };
          const visible = el => { const r = el.getBoundingClientRect(); const cs = getComputedStyle(el); return r.width > 0 && r.height > 0 && cs.visibility !== 'hidden' && cs.display !== 'none' && cs.opacity !== '0'; };
          const generic = () => {
            if (!top || !document.body) return false;
            const found = document.querySelectorAll('[id*="cookie" i],[class*="cookie" i],[id*="consent" i],[class*="consent" i],[id*="gdpr" i],[class*="gdpr" i],[aria-label*="cookie" i],[aria-label*="consent" i],[id*="privacy" i],[class*="privacy" i],[role=dialog],[role=alertdialog],[aria-modal=true]');
            // Plus every button labelled as a reject: its box may have no telling id or class.
            const all = buttonsIn(document), labelled = [];
            for (let i = 0; i < all.length && i < 2000; i++) if (isReject(all[i])) labelled.push(all[i]);
            const candidates = Array.from(found).slice(0, 300).concat(labelled);
            const seen = new Set();
            let acted = false;
            positions = new Map();
            // A banner is small; a match that holds most of the page (a wrapper with "consent" in
            // its class) would make reading its text slow, and isn't a banner.
            const small = el => el.getElementsByTagName('*').length < 1500;
            for (const el of candidates) {
              if (!small(el)) continue;
              // Cheap wording check first: most matches (a "cookie-policy" footer link) end here.
              if (!BANNER.test((el.textContent || '').slice(0, 4000)) && !labelled.includes(el)) {
                if (!el.closest('[role=dialog],[aria-modal=true]')) continue;
              }
              const box = fixedAncestor(el);
              if (!box || seen.has(box) || clicked.has(box) || !small(box) || !visible(box)) continue;
              seen.add(box);
              const text = (box.innerText || '').slice(0, 4000);
              if (text.length > 3500 || !BANNER.test(text)) continue;
              // A sign-in, search or newsletter form isn't a cookie banner.
              if (box.matches('header, nav') || box.querySelector('nav, input[type=password], input[type=email], input[type=text], input[type=search], textarea')) continue;
              const buttons = Array.from(buttonsIn(box)).filter(visible);
              if (!buttons.some(b => { const t = label(b); return t.length <= 40 && ACCEPT.test(t); })) continue;
              const reject = buttons.find(isReject);
              if (reject) { if (press(reject, 'generic')) { acted = true; clicked.add(box); hideIfStillShown(box); } continue; }
              const r = box.getBoundingClientRect();
              const big = r.width * r.height > 0.4 * innerWidth * innerHeight;
              clicked.add(box);
              hideEl(box);
              if (big) unlock();
              acted = true;
            }
            return acted;
          };

          // Rules are a few selector lookups and run on every change. The wording search reads
          // styles, so it backs off: 0.5 s, 1 s, 1.5 s … apart, at most 8 times.
          let lastGeneric = 0, genericRuns = 0;
          const tick = () => {
            if (clicks >= 8 || state.done) return;
            const t0 = performance.now();
            for (const rule of RULES) runRule(rule);
            if (genericRuns < 8 && t0 - lastGeneric > 500 * genericRuns) { lastGeneric = t0; genericRuns++; generic(); state.generic = (state.generic || 0) + performance.now() - t0; }
            else if (genericRuns < 8) schedule();
            state.ms += performance.now() - t0; state.runs++;
          };
          let pending = 0;
          function schedule() { if (!pending) pending = setTimeout(() => { pending = 0; tick(); }, 300); }
          const start = () => {
            tick();
            const observer = new MutationObserver(schedule);
            observer.observe(document.documentElement, { childList: true, subtree: true });
            // Banners appear in the first seconds; after that the page is left alone.
            setTimeout(() => { observer.disconnect(); state.done = true; }, 20000);
          };
          if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start, { once: true });
          else start();
        })();
        """
    }

    static let pageScript = WKUserScript(source: source, injectionTime: .atDocumentStart,
                                         forMainFrameOnly: false, in: .defaultClient)
}
