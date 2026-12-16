import XCTest
@testable import GroypSurfer

/// The torrc for each bridge mode, bridge-line parsing and tor's log, without running tor.
final class TorConfigTests: XCTestCase {
    private let paths = TorConfig.Paths(dataDirectory: "/Users/me/Library/Application Support/Parallax/Tor",
                                        torDirectory: "/Applications/Groyp Surfer.app/Contents/Resources/GroypSurferTor")

    private let ptConfig = Data("""
    {
      "recommendedDefault" : "obfs4",
      "bridges" : {
        "meek" : ["meek_lite 192.0.2.20:80 url=https://example.test front=www.example.test utls=HelloRandomizedALPN"],
        "obfs4" : [
          "obfs4 192.0.2.1:443 AAAA cert=abc iat-mode=0",
          "obfs4 192.0.2.2:80 BBBB cert=def iat-mode=1"
        ],
        "snowflake" : ["snowflake 192.0.2.3:80 2B28 fingerprint=2B28 url=https://example.test/ ice=stun:stun.example.test:3478"]
      }
    }
    """.utf8)

    private func lines(_ torrc: String) -> [String] { torrc.split(separator: "\n").map(String.init) }

    func testTorrcWithoutBridges() {
        let torrc = TorConfig.torrc(paths: paths, socksPort: 51234, ownerPID: 4242, bridges: [])
        let l = lines(torrc)
        XCTAssertTrue(l.contains("DataDirectory \(paths.dataDirectory)"))
        XCTAssertTrue(l.contains("GeoIPFile \(paths.torDirectory)/geoip"))
        XCTAssertTrue(l.contains("GeoIPv6File \(paths.torDirectory)/geoip6"))
        // Loopback only, on the port Groyp Surfer picked, with per-window circuits.
        XCTAssertTrue(l.contains("SocksPort 127.0.0.1:51234 IsolateSOCKSAuth ExtendedErrors"))
        XCTAssertTrue(l.contains("ClientOnly 1"))
        XCTAssertTrue(l.contains("AvoidDiskWrites 1"))
        XCTAssertTrue(l.contains("__OwningControllerProcess 4242"))
        XCTAssertTrue(l.contains("Log notice stdout"))
        XCTAssertFalse(torrc.contains("UseBridges"))
        XCTAssertFalse(torrc.contains("ClientTransportPlugin"))
        XCTAssertFalse(torrc.contains("ControlPort"), "no control port: nothing else on the Mac can steer this tor")
        XCTAssertTrue(torrc.hasSuffix("\n"))
    }

    func testTorrcForEachBuiltInBridge() {
        for (mode, expected) in [(TorBridgeMode.obfs4, 2), (.snowflake, 1), (.meek, 1)] {
            let bridges = TorConfig.bridges(for: mode, custom: "", ptConfig: ptConfig)
            XCTAssertEqual(bridges.count, expected, mode.rawValue)
            let torrc = TorConfig.torrc(paths: paths, socksPort: 9150, ownerPID: 1, bridges: bridges)
            let l = lines(torrc)
            XCTAssertTrue(l.contains("UseBridges 1"), mode.rawValue)
            XCTAssertEqual(l.filter { $0.hasPrefix("Bridge ") }.count, expected, mode.rawValue)
            let transport = mode == .meek ? "meek_lite" : mode.rawValue
            XCTAssertTrue(l.filter { $0.hasPrefix("Bridge ") }.allSatisfy { $0.hasPrefix("Bridge \(transport) ") }, mode.rawValue)
            // The plugins are found relative to tor's folder, so a path with spaces can't break the line.
            XCTAssertTrue(l.contains("ClientTransportPlugin meek_lite,obfs2,obfs3,obfs4,scramblesuit,webtunnel exec pluggable_transports/lyrebird"))
            XCTAssertTrue(l.contains("ClientTransportPlugin snowflake exec pluggable_transports/lyrebird"))
            XCTAssertTrue(l.contains { $0.hasPrefix("ClientTransportPlugin conjure exec pluggable_transports/conjure-client") })
        }
    }

    func testNoneAndMissingConfigGiveNoBridges() {
        XCTAssertEqual(TorConfig.bridges(for: .none, custom: "obfs4 1.2.3.4:5 X", ptConfig: ptConfig), [])
        XCTAssertEqual(TorConfig.bridges(for: .obfs4, custom: "", ptConfig: nil), [])
        XCTAssertEqual(TorConfig.bridges(for: .obfs4, custom: "", ptConfig: Data("not json".utf8)), [])
    }

    func testCustomBridgesTorrc() {
        let custom = """
        Bridge obfs4 192.0.2.9:443 CCCC cert=xyz iat-mode=0
        snowflake 192.0.2.4:80 DDDD fingerprint=DDDD url=https://example.test/
        """
        let bridges = TorConfig.bridges(for: .custom, custom: custom, ptConfig: ptConfig)
        let torrc = TorConfig.torrc(paths: paths, socksPort: 9150, ownerPID: 1, bridges: bridges)
        XCTAssertTrue(torrc.contains("\nBridge obfs4 192.0.2.9:443 CCCC cert=xyz iat-mode=0\n"))
        XCTAssertTrue(torrc.contains("\nBridge snowflake 192.0.2.4:80 DDDD fingerprint=DDDD url=https://example.test/\n"))
        XCTAssertFalse(torrc.contains("Bridge Bridge"))
    }

    func testCustomBridgeParsing() {
        let text = """

          Bridge obfs4 192.0.2.1:443 AAAA cert=abc iat-mode=0
        # a comment
        obfs4\t192.0.2.2:80   BBBB cert=def iat-mode=1
        bridge webtunnel [2001:db8::1]:443 EEEE url=https://example.test/x
        192.0.2.7:9001
        Bridge
        """
        XCTAssertEqual(TorConfig.parseCustomBridges(text), [
            "obfs4 192.0.2.1:443 AAAA cert=abc iat-mode=0",
            "obfs4 192.0.2.2:80 BBBB cert=def iat-mode=1",
            "webtunnel [2001:db8::1]:443 EEEE url=https://example.test/x",
            "192.0.2.7:9001",
            "Bridge",
        ])
        XCTAssertEqual(TorConfig.parseCustomBridges(" \n\n# only a comment\n"), [])
        // Windows line endings from a pasted e-mail.
        XCTAssertEqual(TorConfig.parseCustomBridges("obfs4 1.2.3.4:5 X\r\nobfs4 6.7.8.9:10 Y\r\n"),
                       ["obfs4 1.2.3.4:5 X", "obfs4 6.7.8.9:10 Y"])
    }

    func testBootstrapLines() {
        XCTAssertEqual(TorConfig.parse("Dec 15 00:34:18.000 [notice] Bootstrapped 63% (loading_descriptors): Loading relay descriptors"),
                       .bootstrap(percent: 63, summary: "Loading relay descriptors"))
        XCTAssertEqual(TorConfig.parse("Dec 15 00:34:21.000 [notice] Bootstrapped 100% (done): Done"),
                       .bootstrap(percent: 100, summary: "Done"))
        XCTAssertEqual(TorConfig.parse("[notice] Bootstrapped 0% (starting): Starting"),
                       .bootstrap(percent: 0, summary: "Starting"))
        XCTAssertNil(TorConfig.parse("[notice] Bootstrapped many% (x): y"))
    }

    func testSocksAndErrorLines() {
        XCTAssertEqual(TorConfig.parse("Dec 15 00:34:10.000 [notice] Opened Socks listener connection (ready) on 127.0.0.1:51234"),
                       .socksListening(port: 51234))
        XCTAssertEqual(TorConfig.parse("[warn] Could not bind to 127.0.0.1:9150: Address already in use. Is Tor already running?"),
                       .portInUse)
        XCTAssertEqual(TorConfig.parse("Dec 15 00:00:00.000 [err] Reading config failed--see warnings above."),
                       .problem("Reading config failed--see warnings above."))
        XCTAssertEqual(TorConfig.parse("[warn] Problem bootstrapping. Stuck at 14% (handshake_done): Handshake finished with a relay to build circuits. (Connection refused; CONNECTREFUSED; count 1; recommendation warn; host 74FA at 209.148.46.65:443)"),
                       .problem("Stuck at 14%: Connection refused"))
        XCTAssertNil(TorConfig.parse("[notice] Tor 0.4.9.17 running on Darwin"))
    }

    @MainActor
    func testBridgeSettingsPersist() {
        let defaults = UserDefaults(suiteName: "groyp.tor.\(UUID().uuidString)")!
        let settings = TorSettings(defaults: defaults)
        XCTAssertEqual(settings.bridges, .none)
        settings.bridges = .snowflake
        settings.customBridges = "obfs4 1.2.3.4:5 X"
        let again = TorSettings(defaults: defaults)
        XCTAssertEqual(again.bridges, .snowflake)
        XCTAssertEqual(again.customBridges, "obfs4 1.2.3.4:5 X")
    }
}

/// A Tor window is a private window everywhere, plus the things only Tor needs.
@MainActor
final class TorProfileTests: XCTestCase {
    func testTorIsPrivate() {
        let tor = BrowserProfile.tor
        XCTAssertTrue(tor.isPrivate)
        XCTAssertTrue(tor.isTor)
        XCTAssertFalse(BrowserProfile.private.isTor)
        XCTAssertFalse(tor.recordsHistory)
        XCTAssertFalse(tor.persistsSession)
        XCTAssertNil(tor.defaultsSuiteName)
        XCTAssertNil(tor.dataStoreIdentifier)
        XCTAssertEqual(tor.label, "Tor")
        XCTAssertEqual(WindowRequest(value: "tor#abc"), WindowRequest(profile: .tor, token: "abc"))
    }

    /// Each Tor store is new, throwaway and proxied from the moment it exists: never a direct connection.
    func testTorStoreIsProxiedFromTheStart() {
        let store = BrowserProfile.tor.makeDataStore()
        let other = BrowserProfile.tor.makeDataStore()
        XCTAssertFalse(store === other)
        XCTAssertFalse(store.isPersistent)
        XCTAssertTrue(TorLauncher.shared.isTorStore(store))
        XCTAssertFalse(TorLauncher.shared.isTorStore(BrowserProfile.private.makeDataStore()))
        XCTAssertEqual(store.proxyConfigurations.count, 1)
        XCTAssertFalse(store.proxyConfigurations[0].allowFailover)
        XCTAssertGreaterThan(TorLauncher.shared.socksPort, 0)
    }

    func testTorWebViewsAreHardened() {
        let config = WebViewFactory.makeConfiguration(dataStore: BrowserProfile.tor.makeDataStore())
        XCTAssertFalse(config.preferences.isFraudulentWebsiteWarningEnabled)
        XCTAssertFalse(config.allowsAirPlayForMediaPlayback)
        XCTAssertEqual(config.preferences.value(forKey: "_peerConnectionEnabled") as? Bool, false)
        let webView = WebViewFactory.makeWebView(configuration: config)
        XCTAssertFalse(webView.allowsLinkPreview)

        let plain = WebViewFactory.makeConfiguration(dataStore: .nonPersistent())
        XCTAssertTrue(plain.preferences.isFraudulentWebsiteWarningEnabled)
        XCTAssertTrue(WebViewFactory.makeWebView(configuration: plain).allowsLinkPreview)
    }

    func testTorWindowsMergeOnlyWithTheirOwnStore() {
        let app = AppModel.live()
        let a = TabStore(session: nil, prompter: AlertPrompter(), restore: false, profile: .tor)
        let b = TabStore(session: nil, prompter: AlertPrompter(), restore: false, profile: .tor)
        let priv = TabStore(session: nil, prompter: AlertPrompter(), restore: false, profile: .private)
        _ = app
        XCTAssertFalse(AppModel.canMerge(a, into: b))
        XCTAssertFalse(AppModel.canMerge(a, into: priv))
        XCTAssertTrue(TorLauncher.shared.isTorStore(a.dataStore))
    }

    func testOnionAddresses() {
        XCTAssertEqual(InputClassifier.classify("2gzyxa5ihm7nsggfxnu52rck2vv4rvmdlkiu3zzui5du4xyclen53wid.onion"),
                       .navigate(URL(string: "http://2gzyxa5ihm7nsggfxnu52rck2vv4rvmdlkiu3zzui5du4xyclen53wid.onion/")!))
        // Tor encrypts the whole way to an onion service, so plain HTTP isn't upgraded or refused there.
        XCTAssertNil(NavigationPolicy.httpsUpgrade(of: URL(string: "http://example.onion/")!))
        XCTAssertNotNil(NavigationPolicy.httpsUpgrade(of: URL(string: "http://example.com/")!))
        XCTAssertFalse(NavigationPolicy.isLocalNetworkHost("example.onion"))
    }

    func testHeldSchemes() {
        XCTAssertTrue(TorWindow.needsTor(URL(string: "https://example.com")!))
        XCTAssertTrue(TorWindow.needsTor(URL(string: "http://example.onion")!))
        XCTAssertFalse(TorWindow.needsTor(URL(string: "about:blank")!))
        XCTAssertFalse(TorWindow.needsTor(URL(string: "data:text/plain,hi")!))
    }
}
