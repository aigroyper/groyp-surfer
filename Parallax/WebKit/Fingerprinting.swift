import WebKit

/// Fingerprinting protection: WebKit's own Advanced Fingerprinting Protection, the one Safari
/// turns on for all browsing, plus WebKit's "system fonts only" switch.
///
/// What WebKit does with it on (checked against this system's WebKit in FingerprintingTests):
/// canvas readback (`toDataURL`, `toBlob`, `getImageData`) and Web Audio rendering get a small
/// amount of noise, stable within a page and different between sessions, and `screen` reports
/// the window's size instead of the display's. The noise is a few low bits, so pages look the
/// same. WebGL already reports a generic "Apple GPU", and `hardwareConcurrency` is already capped.
/// Pages also only see the fonts that ship with macOS, not ones the person installed.
///
/// Everything is local: no lists are fetched. Only the fingerprinting bit is set; the other
/// protection bits (HTTPS-first, link decoration filtering, script telemetry) are left alone
/// because they use Apple-hosted lists or change navigation.
@MainActor
enum Fingerprinting {
    /// `_WKWebsiteAdvancedPrivacyProtectionsFingerprintingProtections` (earlier
    /// `_WKWebsiteNetworkConnectionIntegrityPolicyEnhancedTelemetry`): bit 6 of the option set.
    static let protectionsBit: UInt = 1 << 6

    /// Newer WebKit names the option set "advanced privacy protections"; older names it
    /// "network connection integrity policy". Same bits.
    private static let setterNames = ["_setAdvancedPrivacyProtections:", "_setNetworkConnectionIntegrityPolicy:"]
    private static let getterNames = ["_advancedPrivacyProtections", "_networkConnectionIntegrityPolicy"]

    /// Whether this WebKit has the switch at all.
    static var isAvailable: Bool {
        setterNames.contains { WKWebpagePreferences.instancesRespond(to: NSSelectorFromString($0)) }
    }

    /// Turns the protections on or off for one main-frame load. WebKit keeps them for the whole
    /// page, frames included. Other bits already set stay as they are.
    @discardableResult
    static func apply(_ on: Bool, to preferences: WKWebpagePreferences) -> Bool {
        for (setterName, getterName) in zip(setterNames, getterNames) {
            let setter = NSSelectorFromString(setterName), getter = NSSelectorFromString(getterName)
            guard let set = class_getInstanceMethod(object_getClass(preferences), setter),
                  let get = class_getInstanceMethod(object_getClass(preferences), getter) else { continue }
            typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
            typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
            let current = unsafeBitCast(method_getImplementation(get), to: Getter.self)(preferences, getter)
            let next = on ? current | protectionsBit : current & ~protectionsBit
            if next != current {
                unsafeBitCast(method_getImplementation(set), to: Setter.self)(preferences, setter, next)
            }
            return true
        }
        return false
    }

    /// Whether `preferences` has the protections on. Nil when this WebKit has no switch.
    static func isOn(_ preferences: WKWebpagePreferences) -> Bool? {
        for getterName in getterNames {
            let getter = NSSelectorFromString(getterName)
            guard let get = class_getInstanceMethod(object_getClass(preferences), getter) else { continue }
            typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
            return unsafeBitCast(method_getImplementation(get), to: Getter.self)(preferences, getter) & protectionsBit != 0
        }
        return nil
    }

    /// Pages see only the fonts that ship with macOS (Safari's default). A font the person
    /// installed is a strong fingerprint: few others have the same set. WebKit applies the
    /// change to the web view's pages from their next layout.
    static func applyFonts(_ on: Bool, to preferences: WKPreferences) {
        let selector = NSSelectorFromString("_setShouldAllowUserInstalledFonts:")
        let getter = NSSelectorFromString("_shouldAllowUserInstalledFonts")
        guard let set = class_getInstanceMethod(object_getClass(preferences), selector),
              let get = class_getInstanceMethod(object_getClass(preferences), getter) else { return }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        let allow = !on
        if unsafeBitCast(method_getImplementation(get), to: Getter.self)(preferences, getter) != allow {
            unsafeBitCast(method_getImplementation(set), to: Setter.self)(preferences, selector, allow)
        }
    }

    static func allowsUserInstalledFonts(_ preferences: WKPreferences) -> Bool? {
        let getter = NSSelectorFromString("_shouldAllowUserInstalledFonts")
        guard let get = class_getInstanceMethod(object_getClass(preferences), getter) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(get), to: Getter.self)(preferences, getter)
    }
}

/// How hard pages are kept from fingerprinting this Mac (Settings ▸ Shields, and per site).
enum FingerprintingLevel: String, CaseIterable, Identifiable, Codable {
    /// No protection: pages read the real canvas, audio, screen and fonts.
    case off
    /// WebKit's Advanced Fingerprinting Protection and system fonts only (Safari's own).
    case standard
    /// Standard, plus a page script that blanks canvas, WebGL and audio readback and reports
    /// two processor cores (`Fingerprinting.strictSource`). Some drawing and audio sites break.
    case strict

    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: "Off"
        case .standard: "Standard"
        case .strict: "Strict"
        }
    }
    /// WebKit's protection runs for Standard and Strict.
    var usesWebKitProtection: Bool { self != .off }
}

extension Fingerprinting {
    /// The `hardwareConcurrency` pages see in Strict mode, as in Chromium's strict farbling.
    static let strictCoreCount = 2

    /// Strict mode, modeled on Chromium's `parallax_farbling` strict level. Runs in the page's own
    /// world, in every frame, before the page's scripts. It decides from the top-level site whether
    /// Strict applies (the profile's level, unless the site has its own), so one script serves
    /// every tab of the window.
    ///
    /// With Strict on:
    /// - canvas readback (`toDataURL`, `toBlob`, `getImageData`, `OffscreenCanvas.convertToBlob`)
    ///   returns a blank, fully transparent image of the same size;
    /// - WebGL `readPixels` fills the caller's buffer with zeros;
    /// - Web Audio rendering output (`OfflineAudioContext` results, `AnalyserNode` readings) is
    ///   replaced with near-silent noise (±1e-4), and byte readings with 128;
    /// - `navigator.hardwareConcurrency` is 2 (or less when the Mac really has fewer).
    ///
    /// Drawing itself is untouched: pages still show their canvases. Workers keep their own
    /// `navigator`, which user scripts can't reach.
    static func strictSource(defaultLevel: FingerprintingLevel, sites: [String: FingerprintingLevel]) -> String {
        let siteMap = sites.mapValues(\.rawValue)
        let json = (try? JSONSerialization.data(withJSONObject: siteMap, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return """
        (() => {
          const DEFAULT_LEVEL = "\(defaultLevel.rawValue)";
          const SITES = \(json);
          const topOrigin = () => {
            try { if (window.top === window) return location.origin; } catch (e) {}
            const a = location.ancestorOrigins;
            if (a && a.length) return a[a.length - 1];
            try { return window.top.location.origin; } catch (e) {}
            return location.origin;
          };
          let top;
          try { top = new URL(topOrigin()); } catch (e) { return; }
          if (top.protocol !== "https:" && top.protocol !== "http:") return;
          let site = top.hostname.toLowerCase();
          if (site.startsWith("www.")) site = site.slice(4);
          const level = Object.prototype.hasOwnProperty.call(SITES, site) ? SITES[site] : DEFAULT_LEVEL;
          if (level !== "strict") return;

          const define = (proto, name, value) => {
            if (!proto || typeof proto[name] !== "function") return;
            try { Object.defineProperty(proto, name, { value, configurable: true, writable: true }); } catch (e) {}
          };
          const blankCanvas = (w, h) => {
            const c = document.createElement("canvas");
            c.width = w; c.height = h;
            return c;
          };

          // Canvas readback: a blank image of the same size.
          const H = window.HTMLCanvasElement && HTMLCanvasElement.prototype;
          if (H) {
            const toDataURL = H.toDataURL, toBlob = H.toBlob;
            define(H, "toDataURL", function (...args) {
              return toDataURL.apply(blankCanvas(this.width, this.height), args);
            });
            define(H, "toBlob", function (...args) {
              return toBlob.apply(blankCanvas(this.width, this.height), args);
            });
          }
          const blankImageData = (orig) => function (sx, sy, sw, sh, ...rest) {
            const w = Math.abs(Math.trunc(sw)), h = Math.abs(Math.trunc(sh));
            if (!w || !h || !isFinite(w) || !isFinite(h)) return orig.call(this, sx, sy, sw, sh, ...rest);
            return new ImageData(w, h);
          };
          for (const ctx of [window.CanvasRenderingContext2D, window.OffscreenCanvasRenderingContext2D]) {
            if (ctx) define(ctx.prototype, "getImageData", blankImageData(ctx.prototype.getImageData));
          }
          if (window.OffscreenCanvas) {
            const convert = OffscreenCanvas.prototype.convertToBlob;
            define(OffscreenCanvas.prototype, "convertToBlob", function (...args) {
              return convert.apply(new OffscreenCanvas(this.width, this.height), args);
            });
          }

          // WebGL readPixels: zeros.
          for (const gl of [window.WebGLRenderingContext, window.WebGL2RenderingContext]) {
            if (!gl) continue;
            const read = gl.prototype.readPixels;
            define(gl.prototype, "readPixels", function (...args) {
              const result = read.apply(this, args);
              const pixels = args[6];
              if (pixels && ArrayBuffer.isView(pixels)) {
                new Uint8Array(pixels.buffer, pixels.byteOffset, pixels.byteLength).fill(0);
              }
              return result;
            });
          }

          // Web Audio: rendered buffers and analyser readings become near-silent noise.
          const noise = () => (Math.floor(Math.random() * 2001) - 1000) * 1e-7;
          const done = new WeakSet();
          const getChannelData = window.AudioBuffer && AudioBuffer.prototype.getChannelData;
          const blankBuffer = (buffer) => {
            if (!buffer || done.has(buffer) || !getChannelData) return buffer;
            done.add(buffer);
            for (let i = 0; i < buffer.numberOfChannels; i++) {
              const data = getChannelData.call(buffer, i);
              for (let j = 0; j < data.length; j++) data[j] = noise();
            }
            return buffer;
          };
          const Offline = window.OfflineAudioContext || window.webkitOfflineAudioContext;
          if (Offline) {
            const start = Offline.prototype.startRendering;
            define(Offline.prototype, "startRendering", function (...args) {
              const result = start.apply(this, args);
              return result && typeof result.then === "function" ? result.then(blankBuffer) : result;
            });
          }
          const Completion = window.OfflineAudioCompletionEvent;
          if (Completion) {
            const desc = Object.getOwnPropertyDescriptor(Completion.prototype, "renderedBuffer");
            if (desc && desc.get) {
              try {
                Object.defineProperty(Completion.prototype, "renderedBuffer", {
                  get() { return blankBuffer(desc.get.call(this)); }, configurable: true, enumerable: desc.enumerable
                });
              } catch (e) {}
            }
          }
          const A = window.AnalyserNode && AnalyserNode.prototype;
          if (A) {
            for (const name of ["getFloatFrequencyData", "getFloatTimeDomainData"]) {
              const orig = A[name];
              define(A, name, function (array, ...rest) {
                const result = orig.call(this, array, ...rest);
                if (array && ArrayBuffer.isView(array)) for (let i = 0; i < array.length; i++) array[i] = noise();
                return result;
              });
            }
            for (const name of ["getByteFrequencyData", "getByteTimeDomainData"]) {
              const orig = A[name];
              define(A, name, function (array, ...rest) {
                const result = orig.call(this, array, ...rest);
                if (array && ArrayBuffer.isView(array)) array.fill(128);
                return result;
              });
            }
          }

          // Processor count: fixed.
          try {
            const real = navigator.hardwareConcurrency;
            const cores = typeof real === "number" && real > \(strictCoreCount) ? \(strictCoreCount) : real;
            Object.defineProperty(Navigator.prototype, "hardwareConcurrency", {
              get() { return cores; }, configurable: true, enumerable: true
            });
          } catch (e) {}
        })();
        """
    }

    static func strictScript(defaultLevel: FingerprintingLevel, sites: [String: FingerprintingLevel]) -> WKUserScript {
        WKUserScript(source: strictSource(defaultLevel: defaultLevel, sites: sites),
                     injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
    }
}

