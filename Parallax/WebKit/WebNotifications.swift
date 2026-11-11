import AppKit
import UserNotifications
import WebKit

/// Page notifications for sites whose WebKit build has no Notification object.
///
/// Push (a closed tab waking up for Gmail or Slack) is not available from WKWebView.
/// A page that calls `new Notification` while it is open is shown as a banner, and
/// Parallax asks before the first one. The script runs in the page world. The site
/// name comes from WebKit’s origin, not from the message.
@MainActor
final class WebNotificationBridge: NSObject, WKScriptMessageHandlerWithReply {
    static let handlerName = "parallaxNotify"

    var sitePolicy: (String) -> SitePolicy = { _ in SitePolicy() }
    var remember: (SiteChoice, String) -> Void = { _, _ in }
    var prompter: UserPrompting?
    var post: (String) -> Void = { _ in }
    /// Hosts allowed until the next main-frame navigation. Not written to disk.
    private var temporary: Set<String> = []

    func expireTemporary() {
        temporary.removeAll()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        let origin = message.frameInfo.securityOrigin
        let host = SiteHost.stripWWW(origin.host)
        guard !host.isEmpty, origin.protocol == "https" || origin.host == "localhost" else {
            replyHandler(["permission": "denied"], nil)
            return
        }
        let body = message.body as? [String: Any]
        let type = body?["type"] as? String ?? "sync"
        let policy = sitePolicy(host)
        switch type {
        case "show":
            let allowed = policy.notifications == .allow || temporary.contains(host)
            if allowed {
                let title = Self.clip(body?["title"] as? String, max: 120)
                let text = Self.clip(body?["body"] as? String, max: 500)
                if !title.isEmpty { deliver(title: title, body: text) }
            }
            replyHandler(["ok": allowed], nil)
        case "request":
            switch policy.notifications {
            case .allow:
                replyHandler(["permission": "granted"], nil)
            case .deny:
                temporary.remove(host)
                replyHandler(["permission": "denied"], nil)
            case .ask:
                let site = origin.host
                guard let prompter else {
                    replyHandler(["permission": "denied"], nil)
                    return
                }
                prompter.choose(
                    title: "Allow “\(site)” to show notifications?",
                    message: "Parallax shows a banner while the site is open. Closed tabs do not receive push alerts.",
                    options: ["Don’t Allow", "Allow once", "Always allow"]
                ) { [weak self] index in
                    switch index {
                    case 1:
                        self?.temporary.insert(host)
                        replyHandler(["permission": "granted"], nil)
                    case 2:
                        self?.remember(.allow, host)
                        replyHandler(["permission": "granted"], nil)
                    default:
                        self?.temporary.remove(host)
                        self?.remember(.deny, host)
                        replyHandler(["permission": "denied"], nil)
                    }
                }
            }
        default:
            let permission = policy.notifications == .allow ? "granted"
                : (policy.notifications == .deny ? "denied" : "default")
            replyHandler(["permission": permission], nil)
        }
    }

    private func deliver(title: String, body: String) {
        if NSApp.isActive {
            post(body.isEmpty ? title : "\(title) — \(body)")
            return
        }
        SystemNotifications.post(title: title, body: body)
    }

    private static func clip(_ value: String?, max: Int) -> String {
        let text = (value ?? "").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count <= max { return text }
        return String(text.prefix(max))
    }

    static let pageSource = """
    (() => {
      if (window.__pxNotify || typeof Notification !== "undefined") return;
      window.__pxNotify = true;
      var permission = "default";
      function post(body) {
        try { return webkit.messageHandlers.parallaxNotify.postMessage(body); }
        catch (e) { return Promise.resolve({permission: "denied"}); }
      }
      post({type: "sync"}).then(function (answer) {
        if (answer && answer.permission) permission = answer.permission;
      });
      function ParallaxNotification(title, options) {
        if (permission !== "granted") return;
        var body = options && options.body ? String(options.body) : "";
        post({type: "show", title: String(title || ""), body: body});
      }
      ParallaxNotification.requestPermission = function (callback) {
        var pending = post({type: "request"}).then(function (answer) {
          permission = (answer && answer.permission) || "denied";
          return permission;
        });
        if (typeof callback === "function") pending.then(callback);
        return pending;
      };
      Object.defineProperty(ParallaxNotification, "permission", { get: function () { return permission; } });
      ParallaxNotification.maxActions = 0;
      window.Notification = ParallaxNotification;
    })();
    """

    static var pageScript: WKUserScript {
        WKUserScript(source: pageSource, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }
}

private enum SystemNotifications {
    static func post(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
