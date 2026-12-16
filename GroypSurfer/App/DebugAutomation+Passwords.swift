#if DEBUG
import AppKit
import Network
import SwiftUI
import WebKit

/// DEBUG automation for the password manager. Only made-up logins on `.test` hosts and this Mac.
///
///   pwserve              – serve test sign-in pages on 127.0.0.1 (logs the port)
///   pwopen:<path>        – open a served page: / (sign-in), /signup, /frame (sign-in in a same-origin frame)
///   pwclick:<selector>   – a real click on the element (`frame:<selector>` looks in the page's iframe)
///   pwtype:<text>        – real key presses into the focused field (`\r` is Return)
///   pwcard:<name>       – draw the save card alone to <name>.png
///   pwstate              – the save prompt, the suggestion list, the field in use, the saved logins
///   pwpick:<n>           – choose row n of the suggestion list
///   pwsave | pwnever | pwdismiss – answer the save prompt
///   pwgen                – Use a strong password in the new-password field in use
///   pwmenu               – log the field's right-click Passwords submenu
///   pwvalue:<selector>   – log whether the field is filled (its length, never the value)
///   pwverify:<n>,<text>  – log whether saved login n's password is <text>
///   pwadd:<origin>,<user>,<password> | pwunlock | pwexport:<path> | pwimport:<path>
///   pwreset              – delete this profile's saved logins on .test hosts and 127.0.0.1
///   pwstorage            – the encrypted file (path, size, whether it holds the test logins' text),
///                          the key's state and the lock; never a password
///   pwretry              – ask the keychain for the key again
extension DebugAutomation {
    private static var server: NWListener?
    private static var serverPort: UInt16 = 0

    static func runPasswords(_ cmd: String, _ arg: String, store: TabStore) async {
        let tab = store.selectedTab
        switch cmd {
        case "pwserve":
            await startServer()
            log("  port=\(serverPort)")
        case "pwopen":
            if serverPort == 0 { await startServer() }
            NSApp.activate(ignoringOtherApps: true)
            store.window?.makeKeyAndOrderFront(nil)
            tab?.armTypedHTTP()
            _ = store.submitAddress("http://127.0.0.1:\(serverPort)\(arg.isEmpty ? "/" : arg)")
            try? await Task.sleep(for: .seconds(1.5))
        case "pwclick":
            guard let tab else { return }
            let inFrame = arg.hasPrefix("frame:")
            let selector = inFrame ? String(arg.dropFirst(6)) : arg
            let js = """
            const frame = inFrame ? document.querySelector('iframe') : null;
            const el = (frame ? frame.contentDocument : document).querySelector(sel);
            if (!el) return null;
            const r = el.getBoundingClientRect(); const off = frame ? frame.getBoundingClientRect() : {left: 0, top: 0};
            return [off.left + r.left + r.width / 2, off.top + r.top + r.height / 2];
            """
            guard let xy = try? await tab.webView.callAsyncJavaScript(js, arguments: ["sel": selector, "inFrame": inFrame],
                                                                    in: nil, contentWorld: .page) as? [Double], xy.count == 2,
                  let window = tab.webView.window else { log("  no element \(arg)"); return }
            let point = tab.webView.convert(NSPoint(x: xy[0], y: xy[1]), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
                else { continue }
                // Straight to the web view, as the tests do: this copy is often not the active app.
                if type == .leftMouseDown { tab.webView.mouseDown(with: event) } else { tab.webView.mouseUp(with: event) }
            }
            try? await Task.sleep(for: .milliseconds(400))
        case "pwtype":
            guard let webView = tab?.webView, let window = webView.window else { return }
            for char in arg.replacingOccurrences(of: "\\r", with: "\r") {
                let s = String(char)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, characters: s, charactersIgnoringModifiers: s,
                                                       isARepeat: false, keyCode: s == "\r" ? 36 : 0) else { continue }
                    if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(300))
        case "pwstate":
            if let prompt = tab?.passwordPrompt {
                log("  prompt=\(prompt.replacing == nil ? "save" : "update") origin=\(prompt.origin) user=\(prompt.username) pwlen=\(prompt.password.count)")
            } else {
                log("  prompt=nil")
            }
            log("  list=\(PasswordSuggestions.shared.shownTitles)")
            if let ref = tab?.passwordState.field {
                log("  field=\(ref.field.kind.rawValue) origin=\(ref.origin) main=\(ref.frame.isMainFrame) max=\(ref.field.maxLength)")
            }
            for (i, login) in (store.passwordStore?.logins ?? []).enumerated() {
                log("  login[\(i)] \(login.origin) user=\(login.username) used=\(login.timesUsed)")
            }
            log("  window=\(store.passwordWindow) neverSave=\(store.settings.passwordNeverSave) notice=\(store.notice?.text ?? "nil")")
        case "pwpick":
            PasswordSuggestions.shared.pick(Int(arg) ?? 0)
            try? await Task.sleep(for: .milliseconds(400))
        case "pwsave":
            if let tab, let prompt = tab.passwordPrompt { store.acceptPasswordPrompt(prompt, in: tab) }
        case "pwnever":
            if let tab, let prompt = tab.passwordPrompt { store.neverSavePasswords(for: prompt, in: tab) }
        case "pwdismiss":
            if let tab { store.dismissPasswordPrompt(in: tab) }
        case "pwgen":
            if let tab, let ref = tab.passwordState.field { store.useStrongPassword(in: tab, at: ref) }
            try? await Task.sleep(for: .milliseconds(400))
        case "pwmenu":
            guard let tab else { return }
            let item = store.passwordMenuItem(for: tab)
            log("  menu=\(item?.submenu?.items.map(\.title) ?? [])")
        case "pwvalue":
            guard let tab else { return }
            let inFrame = arg.hasPrefix("frame:")
            let selector = inFrame ? String(arg.dropFirst(6)) : arg
            let js = "const d = inFrame ? document.querySelector('iframe').contentDocument : document; const el = d.querySelector(sel); return el ? el.value.length : -1;"
            let n = try? await tab.webView.callAsyncJavaScript(js, arguments: ["sel": selector, "inFrame": inFrame], in: nil, contentWorld: .page)
            log("  \(arg) length=\(n.map { "\($0)" } ?? "nil")")
        case "pwverify":
            let parts = arg.split(separator: ",", maxSplits: 1).map(String.init)
            guard parts.count == 2, let i = Int(parts[0]), let passwords = store.passwordStore, passwords.logins.indices.contains(i) else { return }
            log("  login[\(i)] matches=\(passwords.password(for: passwords.logins[i]) == parts[1])")
        case "pwadd":
            let parts = arg.split(separator: ",", maxSplits: 2).map(String.init)
            guard parts.count == 3, let origin = LoginOrigin(parts[0]), isTestHost(origin) else { log("  refused"); return }
            log("  added=\(store.passwordStore?.add(origin: origin, username: parts[1], password: parts[2]) != nil) error=\(store.passwordStore?.lastError ?? "nil")")
        case "pwcard":
            // The page snapshot `snap` composites hides SwiftUI overlays, so draw the save card alone.
            guard let tab, tab.passwordPrompt != nil else { log("  no prompt"); return }
            let renderer = ImageRenderer(content: PasswordSavePromptView(store: store, tab: tab)
                .environment(\.theme, store.settings.theme.tokens).frame(width: 380))
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let url = outputDir.appendingPathComponent("\(arg.isEmpty ? "pwcard" : arg).png")
                try? png.write(to: url)
                log("  saved \(url.path)")
            }
        case "pwunlock":
            PasswordUnlock.shared.unlockForAutomation()
        case "pwexport":
            guard let passwords = store.passwordStore, PasswordUnlock.shared.isUnlocked() else { log("  locked"); return }
            let text = PasswordCSV.export(passwords.exportRows().filter { LoginOrigin($0.url).map(isTestHost) ?? false })
            try? Data(text.utf8).write(to: URL(fileURLWithPath: arg))
            log("  exported bytes=\(text.utf8.count)")
        case "pwimport":
            guard let text = try? String(contentsOfFile: arg, encoding: .utf8), let passwords = store.passwordStore else { return }
            switch PasswordCSV.parse(text) {
            case .success(let rows): log("  \(passwords.importRows(rows.filter { PasswordCSV.origin(of: $0.url).map(isTestHost) ?? false }).message)")
            case .failure(let error): log("  \(error.message)")
            }
        case "pwstorage":
            let storage = SafeStorage.shared
            let url = storage.passwordsFile(for: store.ownerProfile)
            let data = try? Data(contentsOf: url)
            let perms = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int).map { String($0, radix: 8) } ?? "-"
            let plainHits = (store.passwordStore?.logins ?? []).filter { login in
                guard let data else { return false }
                return data.range(of: Data(login.username.utf8)) != nil || data.range(of: Data(login.displayHost.utf8)) != nil
            }.count
            log("  file=\(url.path) exists=\(data != nil) bytes=\(data?.count ?? 0) mode=\(perms) plaintextHits=\(plainHits)")
            log("  keyInMemory=\(storage.hasKeyInMemory) failure=\(storage.lastFailure.map { "\($0)" } ?? "nil") lock=\(store.passwordStore?.lock.map { "\($0)" } ?? "nil")")
            log("  encryptedFiles=\(storage.encryptedFiles().map(\.lastPathComponent))")
        case "pwretry":
            PasswordStore.retryLocked()
            log("  lock=\(store.passwordStore?.lock.map { "\($0)" } ?? "nil") logins=\(store.passwordStore?.logins.count ?? 0)")
        case "pwreset":
            guard let passwords = store.passwordStore else { return }
            for login in passwords.logins where login.loginOrigin.map(isTestHost) ?? false { passwords.delete(login) }
            log("  left=\(passwords.logins.count) error=\(passwords.lastError ?? "nil")")
        default:
            log("unknown command \(cmd)")
        }
    }

    private static func isTestHost(_ origin: LoginOrigin) -> Bool {
        origin.host.hasSuffix(".test") || origin.host == "127.0.0.1" || origin.host == "localhost"
    }

    static let pages: [String: String] = [
        "/": """
        <html><head><title>Sign in</title></head><body style="font:16px sans-serif;padding:20px">
        <form id=f action="/welcome" method=get>
          <input id=u name=email autocomplete=username placeholder=Email style="display:block;width:300px;height:30px;margin:6px 0">
          <input id=p name=pw type=password autocomplete=current-password placeholder=Password style="display:block;width:300px;height:30px;margin:6px 0">
          <button id=b>Sign in</button>
        </form></body></html>
        """,
        "/signup": """
        <html><head><title>Create account</title></head><body style="font:16px sans-serif;padding:20px">
        <form id=f action="/welcome" method=get>
          <input id=u name=email type=email autocomplete=email placeholder=Email style="display:block;width:300px;height:30px;margin:6px 0">
          <input id=p1 name=pw type=password autocomplete=new-password maxlength=16 placeholder="New password" style="display:block;width:300px;height:30px;margin:6px 0">
          <input id=p2 name=pw2 type=password autocomplete=new-password maxlength=16 placeholder="Confirm password" style="display:block;width:300px;height:30px;margin:6px 0">
          <button id=b>Create account</button>
        </form></body></html>
        """,
        "/frame": "<html><head><title>Framed</title></head><body><iframe src='/' style='width:520px;height:260px;border:1px solid #888'></iframe></body></html>",
        "/welcome": "<html><head><title>Welcome</title></head><body style='font:16px sans-serif;padding:20px'>Signed in.</body></html>",
    ]

    private static func startServer() async {
        guard server == nil, let listener = try? NWListener(using: .tcp, on: .any) else { return }
        let queue = DispatchQueue(label: "pw-automation-server")
        let pages = self.pages
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let path = String(target.split(separator: "?").first ?? "/")
                let body = pages[path] ?? "not found"
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        server = listener
        for _ in 0..<100 {
            if let port = listener.port?.rawValue, port != 0 { serverPort = port; return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
#endif
