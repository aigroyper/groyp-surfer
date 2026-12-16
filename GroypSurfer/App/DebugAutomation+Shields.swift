#if DEBUG
import AppKit
import WebKit

/// DEBUG automation for Shields and window-hide picture in picture.
///   shieldsstate             – log the selected tab's Shields: count, level, scripts, forget me
///   shieldset:<name>,<value> – fingerprinting:<off|standard|strict>, blockscripts|showcount|showbutton|forget|fullurls:<on|off>
///   minimize | deminimize | hideapp | unhideapp – take the window out of view and back
///   fakevideo                – a muted canvas video filling the page, playing (for picture in picture)
extension DebugAutomation {
    static let shieldsCommands: Set<String> = [
        "shieldsstate", "shieldset", "minimize", "deminimize", "hideapp", "unhideapp", "fakevideo",
    ]

    static func shieldsCommand(_ cmd: String, _ arg: String, store: TabStore) async {
        let parts = arg.components(separatedBy: ",")
        let on = parts.count > 1 ? parts[1] != "off" : true
        switch cmd {
        case "shieldsstate":
            guard let tab = store.selectedTab else { return }
            let site = SiteHost.key(for: tab.displayURL)
            log("  site=\(site ?? "-") blocked=\(tab.blockedCount) blocking=\(store.blocksAds(on: tab))"
                + " level=\(store.fingerprintingLevel(forSite: site).rawValue)"
                + " scripts=\(site.map(store.allowsJavaScript(onSite:)) ?? true)"
                + " forget=\(site.map(store.forgets(site:)) ?? false) pending=\(store.settings.forgetPending)"
                + " button=\(store.settings.showShieldsButton) count=\(store.settings.shieldsShowCount)")
        case "shieldset":
            switch parts[0] {
            case "fingerprinting": store.settings.fingerprintingLevel = FingerprintingLevel(rawValue: parts.count > 1 ? parts[1] : "") ?? .standard
            case "blockscripts": store.settings.blockScripts = on
            case "showcount": store.settings.shieldsShowCount = on
            case "showbutton": store.settings.showShieldsButton = on
            case "forget": store.settings.forgetSitesOnClose = on
            case "fullurls": store.settings.showFullURLs = on
            default: log("  unknown shield setting \(parts[0])")
            }
        case "minimize": store.window?.miniaturize(nil)
        case "deminimize": store.window?.deminiaturize(nil)
        case "hideapp": NSApp.hide(nil)
        case "unhideapp": NSApp.unhide(nil)
        case "fakevideo":
            let js = """
            const c = document.createElement('canvas'); c.width = 640; c.height = 360;
            const g = c.getContext('2d'); let n = 0;
            setInterval(() => { g.fillStyle = `hsl(${(n += 7) % 360},70%,50%)`; g.fillRect(0, 0, 640, 360); }, 50);
            const v = document.createElement('video'); v.muted = true; v.playsInline = true;
            v.style.cssText = 'position:fixed;inset:0;width:100vw;height:100vh;z-index:99999;background:#000';
            v.srcObject = c.captureStream(20); document.body.appendChild(v);
            await v.play(); return 'playing ' + !v.paused;
            """
            let r = try? await store.selectedTab?.webView.callAsyncJavaScript(js, contentWorld: .page)
            log("  fakevideo -> \(String(describing: r))")
        default: break
        }
    }
}
#endif
