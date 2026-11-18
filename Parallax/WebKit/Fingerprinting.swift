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

extension TabStore {
    var protectsFingerprinting: Bool { settings.protectFingerprinting }
}
