#if DEBUG
import AppKit
import WebKit

/// DEBUG automation for element fullscreen: enter it, leave and re-enter the app, and click inside.
extension DebugAutomation {
    static func runFullscreen(_ cmd: String, _ arg: String, store: TabStore) async {
        switch cmd {
        case "fsenter":
            // `fsenter:<selector>` asks the page to put that element in fullscreen, with a user gesture.
            let js = "await document.querySelector(sel).requestFullscreen(); return 'ok';"
            do {
                let r = try await store.selectedTab?.webView.callAsyncJavaScript(js, arguments: ["sel": arg], in: nil, contentWorld: .page)
                log("  fsenter -> \(String(describing: r))")
            } catch { log("  fsenter error \(error)") }
        case "fsprobe":
            let web = store.selectedTab?.webView
            log("  app active=\(NSApp.isActive) key=\(NSApp.keyWindow.map(describe) ?? "nil") main=\(NSApp.mainWindow.map(describe) ?? "nil")")
            log("  web state=\(web?.fullscreenState.rawValue ?? -1) window=\(web?.window.map(describe) ?? "nil") responder=\(web?.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
            for window in NSApp.windows where window.isVisible {
                log("  win \(describe(window)) level=\(window.level.rawValue) frame=\(window.frame) ignores=\(window.ignoresMouseEvents) alpha=\(window.alphaValue) child=\(window.childWindows?.count ?? 0) parent=\(window.parent.map(describe) ?? "-")")
            }
            if let web, let window = web.window, let frame = window.contentView?.superview {
                let center = CGPoint(x: frame.bounds.midX, y: frame.bounds.midY)
                let hit = frame.hitTest(center)
                log("  hit center=\(hit.map { String(describing: type(of: $0)) } ?? "nil") inWeb=\(hit?.isDescendant(of: web) ?? false)")
            }
        case "appactivate":
            NSApp.activate(ignoringOtherApps: true)
            try? await Task.sleep(for: .seconds(0.5))
        case "appdeactivate":
            NSApp.deactivate()
            try? await Task.sleep(for: .seconds(0.5))
        case "fsclick":
            // `fsclick:<x>,<y>`: a click at a point of the web view's current window (top-left origin).
            let n = arg.split(separator: ",").compactMap { Double($0) }
            guard n.count == 2, let window = store.selectedTab?.webView.window, let frame = window.contentView?.superview else {
                log("  bad fsclick"); return
            }
            let point = CGPoint(x: n[0], y: frame.bounds.height - n[1])
            for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                  clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0) {
                    NSApp.postEvent(event, atStart: false)
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
            try? await Task.sleep(for: .seconds(0.5))
            log("  fsclick key=\(NSApp.keyWindow.map(describe) ?? "nil")")
        default:
            break
        }
    }

    private static func describe(_ window: NSWindow) -> String {
        "\(type(of: window))#\(window.windowNumber)\(window.isKeyWindow ? "[key]" : "")\(window.styleMask.contains(.fullScreen) ? "[fs]" : "")"
    }
}
#endif
