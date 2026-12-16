import WebKit

/// Screen sharing (`navigator.mediaDevices.getDisplayMedia()`).
///
/// WebKit asks the app through a private UI-delegate method
/// (`_webView:requestDisplayCapturePermissionForOrigin:…`, implemented in TabWebController).
/// Without an answer it refuses every request, which is why Meet, Zoom and Teams couldn't share.
/// The app answers with what the person picked: the whole screen or one window. WebKit then shows
/// macOS's own picker, so the person still chooses exactly what the site sees.
/// Like Chrome, nothing is remembered: every share asks again.
@MainActor
enum ScreenSharing {
    /// `WKDisplayCapturePermissionDecision`.
    enum Decision: Int {
        case deny = 0
        case screen = 1
        case window = 2
    }

    /// The prompt's buttons, in order, and what each one answers.
    static let options = ["Don’t Allow", "Share Screen", "Share a Window"]

    static func decision(forOption index: Int) -> Decision {
        switch index {
        case 1: .screen
        case 2: .window
        default: .deny
        }
    }

    static func title(site: String) -> String { "Share your screen with “\(site)”?" }

    static func message(systemAudio: Bool) -> String {
        var text = "The site sees everything in what you pick until you stop sharing. macOS asks which screen or window next."
        if systemAudio { text += " The site also asked for your Mac’s sound." }
        return text
    }

    /// `WKDisplayCaptureState`: 0 none, 1 active, 2 muted. Nil when this WebKit can't tell.
    static func state(of webView: WKWebView) -> Int? {
        let getter = NSSelectorFromString("_displayCaptureState")
        guard let method = class_getInstanceMethod(object_getClass(webView), getter) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int
        return unsafeBitCast(method_getImplementation(method), to: Getter.self)(webView, getter)
    }

    static func isSharing(_ webView: WKWebView) -> Bool {
        (state(of: webView) ?? 0) != 0
    }

    /// Ends the page's screen share. Camera and microphone keep going.
    static func stop(_ webView: WKWebView, done: (() -> Void)? = nil) {
        let setter = NSSelectorFromString("_setDisplayCaptureState:completionHandler:")
        guard let method = class_getInstanceMethod(object_getClass(webView), setter) else {
            done?()
            return
        }
        typealias Setter = @convention(c) (AnyObject, Selector, Int, (@convention(block) () -> Void)?) -> Void
        let completion: @convention(block) () -> Void = { done?() }
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(webView, setter, 0, completion)
    }
}
