import AppKit
import Network
import WebKit
import XCTest
@testable import Parallax

/// The password manager on real pages: form detection with the person's own (trusted) input,
/// the save and update offers, filling, strong passwords, private and Tor windows, and the
/// assistant's lack of access. Logins live in memory (`PasswordStore.makeBackend` under XCTest).
@MainActor
final class PasswordFormTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        PasswordStore.resetShared()
    }

    override func tearDown() async throws {
        PasswordSuggestions.shared.hide()
        windows.forEach { $0.orderOut(nil) }
        windows = []
        PasswordStore.resetShared()
    }

    static let signIn = """
    <html><body style="margin:0;font:16px sans-serif">
    <form id=f action="/session" method=post onsubmit="event.preventDefault(); setTimeout(() => this.remove(), 50)">
      <input id=u name=email autocomplete=username style="display:block;width:300px;height:30px">
      <input id=p name=pass type=password autocomplete=current-password style="display:block;width:300px;height:30px">
      <button id=b style="width:120px;height:30px">Sign in</button>
    </form>
    </body></html>
    """

    static let signUp = """
    <html><body style="margin:0;font:16px sans-serif">
    <form id=f action="/register" onsubmit="event.preventDefault(); setTimeout(() => this.remove(), 50)">
      <input id=u name=email type=email autocomplete=email style="display:block;width:300px;height:30px">
      <input id=p1 type=password autocomplete=new-password maxlength=14 style="display:block;width:300px;height:30px">
      <input id=p2 type=password autocomplete=new-password maxlength=14 style="display:block;width:300px;height:30px">
      <button id=b style="width:120px;height:30px">Create account</button>
    </form>
    </body></html>
    """

    // MARK: Harness

    private func makeStore(profile: BrowserProfile = .personal, owner: BrowserProfile? = nil) -> TabStore {
        let settings = BrowserSettings(defaults: UserDefaults(suiteName: "parallax.tests.passwords.\(UUID().uuidString)")!)
        settings.blockYouTubeAds = false
        settings.blockPrimeVideoAds = false
        settings.allowAgent(host: "login.test", kind: .act, profile: .personal)
        return TabStore(session: nil, prompter: ScriptedPrompter(), restore: false, settings: settings, profile: profile,
                        dataStore: profile.isPrivate ? .nonPersistent() : nil, ownerProfile: owner)
    }

    private func load(_ html: String, in store: TabStore, url: String = "https://login.test/signin") async {
        let webView = store.tabs[0].webView
        if webView.window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.alphaValue = 0
            window.contentView?.addSubview(webView)
            webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
            window.orderBack(nil)
            window.makeKey()
            windows.append(window)
        }
        webView.loadHTMLString(html, baseURL: URL(string: url))
        _ = await eventually(store, "document.readyState === 'complete' && !!document.querySelector('input') ? 'yes' : ''", "yes")
        try? await Task.sleep(for: .milliseconds(100))
    }

    private func js(_ store: TabStore, _ script: String) async -> String {
        let value = try? await store.tabs[0].webView.evaluateJavaScript(script)
        return value.map { "\($0)" } ?? ""
    }

    @discardableResult
    private func eventually(_ store: TabStore, _ script: String, _ expected: String) async -> String {
        var last = ""
        for _ in 0..<60 {
            last = await js(store, script)
            if last == expected { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return last
    }

    private func until(_ condition: () -> Bool, timeout: TimeInterval = 3) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// A real click, as AppKit hands the person's mouse to the web view: the page sees `isTrusted` events.
    /// `inFrame` looks the element up in the page's first iframe.
    private func click(_ store: TabStore, _ selector: String, inFrame: Bool = false) async {
        let webView = store.tabs[0].webView
        let rect = await js(store, """
        (() => {
          const frame = \(inFrame) ? document.querySelector('iframe') : null;
          const el = (frame ? frame.contentDocument : document).querySelector(\(String(reflecting: selector)));
          const r = el.getBoundingClientRect();
          const off = frame ? frame.getBoundingClientRect() : { left: 0, top: 0 };
          return (off.left + r.left + r.width / 2) + ',' + (off.top + r.top + r.height / 2);
        })()
        """)
        let xy = rect.split(separator: ",").compactMap { Double($0) }
        guard xy.count == 2, let window = webView.window else { return XCTFail("no element \(selector): \(rect)") }
        let point = webView.convert(NSPoint(x: xy[0], y: xy[1]), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            if type == .leftMouseDown { webView.mouseDown(with: event) } else { webView.mouseUp(with: event) }
        }
        try? await Task.sleep(for: .milliseconds(150))
    }

    /// Real typing into the focused field.
    private func type(_ store: TabStore, _ text: String) async {
        let webView = store.tabs[0].webView
        guard let window = webView.window else { return }
        for char in text {
            let s = String(char)
            let code: UInt16 = s == "\r" ? 36 : 0
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                   context: nil, characters: s, charactersIgnoringModifiers: s,
                                                   isARepeat: false, keyCode: code) else { continue }
                if type == .keyDown { webView.keyDown(with: event) } else { webView.keyUp(with: event) }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        try? await Task.sleep(for: .milliseconds(100))
    }

    private func signIn(_ store: TabStore, user: String, password: String) async {
        await load(Self.signIn, in: store)
        await click(store, "#u")
        await type(store, user)
        await click(store, "#p")
        await type(store, password)
        await click(store, "#b")
    }

    // MARK: Saving

    func testTrustedSignInOffersToSaveAndSaves() async throws {
        let store = makeStore()
        let tab = store.tabs[0]
        await signIn(store, user: "ada@example.test", password: "correct horse 1")
        await until { tab.passwordPrompt != nil }
        let prompt = try XCTUnwrap(tab.passwordPrompt, "the sign-in is offered for saving")
        XCTAssertEqual(prompt.origin.description, "https://login.test")
        XCTAssertEqual(prompt.username, "ada@example.test")
        XCTAssertEqual(prompt.password, "correct horse 1")
        XCTAssertNil(prompt.replacing)
        store.acceptPasswordPrompt(prompt, in: tab)
        let passwords = try XCTUnwrap(store.passwordStore)
        XCTAssertEqual(passwords.logins.map(\.username), ["ada@example.test"])
        XCTAssertEqual(passwords.logins.first.flatMap { passwords.password(for: $0) }, "correct horse 1")

        // The same password again: nothing to offer.
        await signIn(store, user: "ada@example.test", password: "correct horse 1")
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertNil(tab.passwordPrompt, "an unchanged password isn't offered")

        // A new password for the same username: Update.
        await signIn(store, user: "ada@example.test", password: "battery staple 2")
        await until { tab.passwordPrompt != nil }
        let update = try XCTUnwrap(tab.passwordPrompt)
        XCTAssertEqual(update.replacing?.id, passwords.logins.first?.id)
        store.acceptPasswordPrompt(update, in: tab)
        XCTAssertEqual(passwords.logins.count, 1)
        XCTAssertEqual(passwords.logins.first.flatMap { passwords.password(for: $0) }, "battery staple 2")
    }

    func testNeverForThisSiteAndTheSettingStopTheOffer() async throws {
        let store = makeStore()
        let tab = store.tabs[0]
        await signIn(store, user: "ada", password: "pw-one-1")
        await until { tab.passwordPrompt != nil }
        let prompt = try XCTUnwrap(tab.passwordPrompt)
        store.neverSavePasswords(for: prompt, in: tab)
        XCTAssertEqual(store.settings.passwordNeverSave, ["https://login.test"])
        await signIn(store, user: "ada", password: "pw-two-2")
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertNil(tab.passwordPrompt)

        store.settings.allowSavingPasswords(on: "https://login.test")
        store.settings.offerToSavePasswords = false
        await signIn(store, user: "ada", password: "pw-three-3")
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertNil(tab.passwordPrompt, "Offer to save passwords is off")
    }

    func testAPageCantFakeASubmissionToGetSomethingSaved() async throws {
        let store = makeStore()
        let tab = store.tabs[0]
        await load(Self.signIn, in: store)
        // The page fills the fields itself and submits in every scripted way it can.
        _ = await js(store, """
        document.getElementById('u').value = 'planted'; document.getElementById('p').value = 'planted-pw';
        document.getElementById('p').dispatchEvent(new Event('input', {bubbles: true}));
        document.getElementById('f').requestSubmit();
        document.getElementById('b').click();
        document.getElementById('f').dispatchEvent(new Event('submit', {bubbles: true, cancelable: true}));
        document.getElementById('p').dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true}));
        'done'
        """)
        try? await Task.sleep(for: .milliseconds(1500))
        XCTAssertNil(tab.passwordPrompt)
        XCTAssertNil(tab.passwordState.pending)

        // Even a real click on the button doesn't count a password the person never typed.
        await load(Self.signIn, in: store)
        _ = await js(store, "document.getElementById('u').value = 'planted'; document.getElementById('p').value = 'planted-pw'; 'ok'")
        await click(store, "#b")
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertNil(tab.passwordPrompt)
    }

    func testThePageWorldCantSeeThePasswordScript() async {
        let store = makeStore()
        await load(Self.signIn, in: store)
        let handler = await js(store, "typeof (window.webkit && webkit.messageHandlers && webkit.messageHandlers.parallaxPasswords)")
        XCTAssertEqual(handler, "undefined", "the page can't post to the password handler")
        let api = await js(store, "typeof window.__parallaxPasswords")
        XCTAssertEqual(api, "undefined", "the page can't call the fill function")
    }

    func testSameOriginFrameIsDetectedAndCrossOriginFrameIgnored() async throws {
        let server = try await TinyServer.start(pages: [
            "/": "<html><body style='margin:0'><iframe id=same src='/frame' style='width:500px;height:200px;border:0'></iframe></body></html>",
            "/frame": Self.signIn,
            "/cross": "<html><body style='margin:0'><iframe id=same src='http://localhost:PORT/frame' style='width:500px;height:200px;border:0'></iframe></body></html>",
        ])
        defer { server.stop() }
        let store = makeStore()
        let tab = store.tabs[0]
        let frameReady = "(() => { try { const d = document.querySelector('iframe').contentDocument; return d && d.readyState === 'complete' && d.getElementById('u') ? 'yes' : ''; } catch (e) { return ''; } })()"
        await open("http://127.0.0.1:\(server.port)/", in: store)
        let ready = await eventually(store, frameReady, "yes")
        XCTAssertEqual(ready, "yes")
        try? await Task.sleep(for: .milliseconds(200))
        await click(store, "#u", inFrame: true)
        await until { tab.passwordState.field != nil }
        XCTAssertEqual(tab.passwordState.field?.field.kind, .username)
        XCTAssertFalse(tab.passwordState.field?.frame.isMainFrame ?? true)
        await type(store, "frame-user")
        await click(store, "#p", inFrame: true)
        await type(store, "frame-pw-9")
        await click(store, "#b", inFrame: true)
        await until { tab.passwordPrompt != nil }
        let prompt = try XCTUnwrap(tab.passwordPrompt, "a sign-in in a same-origin frame is offered")
        XCTAssertEqual(prompt.origin.description, "http://127.0.0.1:\(server.port)")
        XCTAssertEqual(prompt.username, "frame-user")
        store.dismissPasswordPrompt(in: tab)

        // A frame from another origin (localhost is not 127.0.0.1) gets no password script at all.
        tab.passwordState.field = nil
        await open("http://127.0.0.1:\(server.port)/cross", in: store)
        try? await Task.sleep(for: .milliseconds(1500))
        let fields = await js(store, "document.querySelector('iframe') ? 'frame' : 'none'")
        XCTAssertEqual(fields, "frame")
        let rect = await frameRect(store)
        let frame = try XCTUnwrap(rect)
        await clickAt(store, CGPoint(x: frame.minX + 150, y: frame.minY + 15))
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(tab.passwordState.field, "a cross-origin frame's fields are ignored")
    }

    private func open(_ url: String, in store: TabStore) async {
        await load("<html></html>", in: store)
        store.tabs[0].armTypedHTTP()
        store.tabs[0].webView.load(URLRequest(url: URL(string: url)!))
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func frameRect(_ store: TabStore) async -> CGRect? {
        let r = await js(store, "(() => { const r = document.querySelector('iframe').getBoundingClientRect(); return r.left + ',' + r.top; })()")
        let xy = r.split(separator: ",").compactMap { Double($0) }
        return xy.count == 2 ? CGRect(x: xy[0], y: xy[1], width: 500, height: 200) : nil
    }

    private func clickAt(_ store: TabStore, _ css: CGPoint) async {
        let webView = store.tabs[0].webView
        guard let window = webView.window else { return }
        let point = webView.convert(NSPoint(x: css.x, y: css.y), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
            else { continue }
            if type == .leftMouseDown { webView.mouseDown(with: event) } else { webView.mouseUp(with: event) }
        }
    }

    // MARK: Filling

    func testFillsTheChosenLoginOnlyOnItsSite() async throws {
        let store = makeStore()
        let tab = store.tabs[0]
        let passwords = try XCTUnwrap(store.passwordStore)
        let mine = try XCTUnwrap(passwords.add(origin: LoginOrigin("https://login.test")!, username: "ada", password: "s3cret-fill"))
        let other = try XCTUnwrap(passwords.add(origin: LoginOrigin("https://other.test")!, username: "eve", password: "elsewhere"))
        await load(Self.signIn, in: store)
        let got1 = await js(store, "document.getElementById('p').value")
        XCTAssertEqual(got1, "", "nothing fills on its own")

        // Clicking into the field records it and lists the login; choosing it fills.
        await click(store, "#u")
        await until { tab.passwordState.field != nil }
        XCTAssertEqual(tab.passwordState.field?.field.kind, .username)
        store.fillLogin(other, in: tab, at: tab.passwordState.field)
        try? await Task.sleep(for: .milliseconds(300))
        let got2 = await js(store, "document.getElementById('p').value")
        XCTAssertEqual(got2, "", "another site's login isn't filled")

        store.fillLogin(mine, in: tab, at: tab.passwordState.field)
        let got3 = await eventually(store, "document.getElementById('p').value", "s3cret-fill")
        XCTAssertEqual(got3, "s3cret-fill")
        let got4 = await js(store, "document.getElementById('u').value")
        XCTAssertEqual(got4, "ada")
        await until { passwords.logins.first { $0.id == mine.id }?.timesUsed == 1 }
        XCTAssertEqual(passwords.logins.first { $0.id == mine.id }?.timesUsed, 1)

        // Submitting what was filled isn't offered again.
        await click(store, "#b")
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertNil(tab.passwordPrompt)
    }

    func testAnHttpsLoginIsNeverFilledIntoAnHttpPage() async throws {
        let store = makeStore()
        let tab = store.tabs[0]
        let passwords = try XCTUnwrap(store.passwordStore)
        let login = try XCTUnwrap(passwords.add(origin: LoginOrigin("https://login.test")!, username: "ada", password: "tls-only"))
        store.tabs[0].armTypedHTTP()
        await load(Self.signIn, in: store, url: "http://login.test/signin")
        store.fillPasswordCommand()
        XCTAssertTrue(store.notice?.text.contains("No saved passwords") == true, store.notice?.text ?? "")
        store.fillLogin(login, in: tab)
        try? await Task.sleep(for: .milliseconds(300))
        let got5 = await js(store, "document.getElementById('p').value")
        XCTAssertEqual(got5, "")
    }

    // MARK: Strong passwords

    func testStrongPasswordFillsBothFieldsWithinMaxlengthAndIsSavedOnSubmit() async throws {
        let store = makeStore()
        let tab = store.tabs[0]
        await load(Self.signUp, in: store)
        await click(store, "#u")
        await type(store, "new@example.test")
        await click(store, "#p1")
        await until { tab.passwordState.field?.field.kind == .new }
        let ref = try XCTUnwrap(tab.passwordState.field)
        XCTAssertEqual(ref.field.kind, .new)
        XCTAssertEqual(ref.field.maxLength, 14)
        store.useStrongPassword(in: tab, at: ref)
        let first = await eventually(store, "document.getElementById('p1').value.length", "14")
        XCTAssertEqual(first, "14", "maxlength is respected")
        let both = await js(store, "document.getElementById('p1').value === document.getElementById('p2').value")
        XCTAssertEqual(both, "1", "the confirm field gets the same password")
        let generated = await js(store, "document.getElementById('p1').value")

        await click(store, "#b")
        let passwords = try XCTUnwrap(store.passwordStore)
        await until { !passwords.logins.isEmpty }
        XCTAssertNil(tab.passwordPrompt, "a generated password is saved without asking")
        XCTAssertEqual(passwords.logins.first?.username, "new@example.test")
        XCTAssertEqual(passwords.logins.first.flatMap { passwords.password(for: $0) }, generated)
    }

    // MARK: Private and Tor windows

    func testPrivateWindowNeverOffersToSaveAndFillsOnlyOnChoice() async throws {
        let store = makeStore(profile: .private, owner: .personal)
        let tab = store.tabs[0]
        XCTAssertEqual(store.passwordWindow, .private)
        let passwords = try XCTUnwrap(store.passwordStore, "a private window fills from its owner's logins")
        let login = try XCTUnwrap(passwords.add(origin: LoginOrigin("https://login.test")!, username: "ada", password: "priv-pw"))
        await signIn(store, user: "someone", password: "typed-in-private")
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertNil(tab.passwordPrompt, "private windows never offer to save")
        XCTAssertNil(tab.passwordState.pending)
        XCTAssertEqual(passwords.logins.count, 1)

        await load(Self.signIn, in: store)
        await click(store, "#p")
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(PasswordSuggestions.shared.isShowing, "no list pops up on focus in a private window")
        let got6 = await js(store, "document.getElementById('p').value")
        XCTAssertEqual(got6, "")
        // The explicit choice (right-click menu or ⌥⌘P) fills.
        XCTAssertNotNil(store.passwordMenuItem(for: tab))
        store.fillLogin(login, in: tab, at: tab.passwordState.field)
        let got7 = await eventually(store, "document.getElementById('p').value", "priv-pw")
        XCTAssertEqual(got7, "priv-pw")
    }

    func testTorWindowNeverSavesOrFills() async throws {
        let personal = try XCTUnwrap(PasswordStore.forProfile(.personal))
        let login = try XCTUnwrap(personal.add(origin: LoginOrigin("https://login.test")!, username: "ada", password: "tor-pw"))
        let store = makeStore(profile: .tor, owner: .personal)
        let tab = store.tabs[0]
        XCTAssertEqual(store.passwordWindow, .tor)
        XCTAssertNil(store.passwordStore, "a Tor window has no logins to fill from")
        XCTAssertNil(store.passwordMenuItem(for: tab))
        store.fillLogin(login, in: tab)
        XCTAssertEqual(store.notice?.text, "Passwords aren’t filled in Tor windows.")
        store.offerToSave(PasswordCandidate(origin: LoginOrigin("https://login.test")!, username: "x", password: "y",
                                            previousPassword: nil, kind: .login), tab: tab)
        XCTAssertNil(tab.passwordPrompt)
        XCTAssertEqual(personal.logins.count, 1)
    }

    // MARK: The assistant

    func testTheAssistantCantReadOrFillPasswords() async throws {
        // No tool is about logins.
        for tool in AgentTool.all {
            XCTAssertFalse(["password", "credential", "login", "autofill", "fill"].contains { tool.name.lowercased().contains($0) }, tool.name)
        }
        let unknown = await AgentActions.perform("fill_password", [:], store: makeStore())
        XCTAssertEqual(unknown["ok"] as? Bool, false)

        let store = makeStore()
        let tab = store.tabs[0]
        let passwords = try XCTUnwrap(store.passwordStore)
        let login = try XCTUnwrap(passwords.add(origin: LoginOrigin("https://login.test")!, username: "ada", password: "never-to-the-model"))
        await load(Self.signIn, in: store)

        // ⌥⌘P from the assistant stays in the page; the browser's Fill Password doesn't run.
        XCTAssertEqual(AgentInput.use(of: .init(key: "p", flags: [.command, .option])), .pageOnly)
        _ = await AgentActions.perform("press_key", ["key": "cmd+alt+p"], store: store)
        try? await Task.sleep(for: .milliseconds(300))
        let got8 = await js(store, "document.getElementById('p').value")
        XCTAssertEqual(got8, "")
        // The assistant's last action counts as driving the tab for a moment.
        try? await Task.sleep(for: .milliseconds(Int(AgentDialogs.grace * 1000) + 200))

        // The person fills; the assistant's reads never carry the password.
        store.fillLogin(login, in: tab)
        let got9 = await eventually(store, "document.getElementById('p').value", "never-to-the-model")
        XCTAssertEqual(got9, "never-to-the-model")
        for (name, args) in [("read_page", [String: Any]()), ("get_page_text", [:]), ("find", ["query": "never-to-the-model"])] {
            let result = await AgentActions.perform(name, args, store: store)
            // `find` repeats the query it was given; what matters is that the page had no match.
            let shown = name == "find" ? "\(result["matches"] ?? "")" : "\(result)"
            XCTAssertFalse(shown.contains("never-to-the-model"), "\(name) leaked the password: \(result)")
            if name == "find" { XCTAssertEqual(result["matches"] as? Int, 0, "a field's value isn't page text") }
        }

        // While the assistant drives the tab, nothing fills.
        AgentDialogs.beginAction(tab.webView)
        _ = await js(store, "document.getElementById('p').value = ''; 'ok'")
        store.fillLogin(login, in: tab)
        try? await Task.sleep(for: .milliseconds(300))
        AgentDialogs.endAction(tab.webView)
        let got10 = await js(store, "document.getElementById('p').value")
        XCTAssertEqual(got10, "")
    }
}


/// A few pages over plain HTTP on this Mac, for same-origin and cross-origin frames.
final class TinyServer: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener

    private init(listener: NWListener, port: UInt16) { self.listener = listener; self.port = port }

    static func start(pages: [String: String]) async throws -> TinyServer {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "tiny-server")
        let box = PortBox()
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body = (pages[path] ?? "not found").replacingOccurrences(of: "PORT", with: "\(box.port)")
                let head = "HTTP/1.1 \(pages[path] == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        for _ in 0..<100 {
            if let port = listener.port?.rawValue, port != 0 {
                box.port = port
                return TinyServer(listener: listener, port: port)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw URLError(.cannotConnectToHost)
    }

    func stop() { listener.cancel() }

    private final class PortBox: @unchecked Sendable { var port: UInt16 = 0 }
}
