import Foundation

/// What the site info button says about the page's connection.
enum SiteConnection: Equatable {
    /// HTTPS and every subresource was HTTPS too.
    case secure
    /// HTTPS page that loaded some content over plain HTTP.
    case mixed
    /// Plain HTTP.
    case insecure
    /// WebKit refused the connection (certificate or TLS error).
    case blocked
    /// A local or app page with no connection to describe.
    case local

    static func of(url: URL?, hasOnlySecureContent: Bool, isLoading: Bool, securityError: Bool) -> SiteConnection {
        if securityError { return .blocked }
        guard let scheme = url?.scheme?.lowercased() else { return .local }
        switch scheme {
        case "https": return hasOnlySecureContent || isLoading ? .secure : .mixed
        case "http": return .insecure
        default: return .local
        }
    }

    var title: String {
        switch self {
        case .secure: "Connection is secure"
        case .mixed: "Parts of this page aren’t secure"
        case .insecure: "Connection is not secure"
        case .blocked: "Connection blocked"
        case .local: "Local page"
        }
    }

    var detail: String {
        switch self {
        case .secure: "Information you send to this site is private while in transit."
        case .mixed: "The page is HTTPS, but some images or scripts came over plain HTTP. Others could see or change them."
        case .insecure: "This page uses plain HTTP. Don’t enter passwords or card numbers here."
        case .blocked: "WebKit couldn’t verify this site’s certificate, so Parallax didn’t load it."
        case .local: "This page doesn’t come from a web server."
        }
    }

    var symbol: String {
        switch self {
        case .secure: "lock.fill"
        case .mixed: "lock.open.fill"
        case .insecure: "exclamationmark.triangle.fill"
        case .blocked: "lock.slash.fill"
        case .local: "doc"
        }
    }

    var isWarning: Bool { self == .mixed || self == .insecure || self == .blocked }
}

/// The per-site permissions the site info panel lists, in display order.
enum SitePermissionRow: CaseIterable, Identifiable {
    case camera, microphone, location, notifications, popups

    var id: Self { self }

    var kind: SitePermissionKind {
        switch self {
        case .camera: .camera
        case .microphone: .microphone
        case .location: .location
        case .notifications: .notifications
        case .popups: .popups
        }
    }

    var title: String {
        switch self {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .location: "Location"
        case .notifications: "Notifications"
        case .popups: "Pop-ups and redirects"
        }
    }

    var symbol: String {
        switch self {
        case .camera: "video"
        case .microphone: "mic"
        case .location: "location"
        case .notifications: "bell"
        case .popups: "macwindow.on.rectangle"
        }
    }

    func choice(in policy: SitePolicy) -> SiteChoice {
        switch self {
        case .camera: policy.camera
        case .microphone: policy.microphone
        case .location: policy.location
        case .notifications: policy.notifications
        case .popups: policy.popups
        }
    }
}

extension SiteChoice {
    /// Label used in the site info panel and Settings.
    var label: String {
        switch self {
        case .ask: "Ask"
        case .allow: "Allow"
        case .deny: "Block"
        }
    }
}
