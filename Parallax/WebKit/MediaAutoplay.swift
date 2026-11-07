import ObjectiveC
import WebKit

/// WKWebView's default autoplay policy plays media only while it is muted.
///
/// A player that calls `play()` with sound on a newly opened page gets `NotAllowedError`,
/// because the click that opened the page belonged to the previous document. Rumble catches
/// that rejection, sets `video.muted = true`, and keeps playing silent. `_WKWebsiteAutoplayPolicyAllow`
/// lets that `play()` keep the page's volume. A page that sets `muted` itself still starts muted.
enum MediaAutoplay {
    /// `_WKWebsiteAutoplayPolicyAllow` in `WKWebpagePreferencesPrivate.h`.
    static let allowPolicy = 1

    static func allowAudiblePlayback(_ preferences: WKWebpagePreferences) {
        let selector = NSSelectorFromString("_setAutoplayPolicy:")
        guard preferences.responds(to: selector),
              let method = class_getInstanceMethod(WKWebpagePreferences.self, selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Int) -> Void
        let setter = unsafeBitCast(method_getImplementation(method), to: Setter.self)
        setter(preferences, selector, allowPolicy)
    }

    static func allowAudiblePlayback(_ configuration: WKWebViewConfiguration) {
        guard let preferences = configuration.defaultWebpagePreferences else { return }
        allowAudiblePlayback(preferences)
        configuration.defaultWebpagePreferences = preferences
        configuration.mediaTypesRequiringUserActionForPlayback = []
    }
}
