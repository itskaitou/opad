import WebKit
import XCTest

final class ContentBlockerRulesTests: XCTestCase {
    func testRulesAreValidJSONWithFiltersWebKitAccepts() throws {
        let data = Data(ContentBlockerRules.encodedRules().utf8)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertGreaterThan(rules.count, ContentBlockerRules.blockedDomains.count - 1)
        for rule in rules {
            let trigger = try XCTUnwrap(rule["trigger"] as? [String: Any])
            let filter = try XCTUnwrap(trigger["url-filter"] as? String)
            XCTAssertFalse(filter.contains("|"), "WebKit url-filter has no alternation: \(filter)")
            XCTAssertNotNil((rule["action"] as? [String: Any])?["type"])
        }
    }

    func testHostFilterMatchesDomainAndSubdomainsOnly() throws {
        let regex = try NSRegularExpression(pattern: ContentBlockerRules.hostFilter("doubleclick.net"))
        func hit(_ s: String) -> Bool { regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
        XCTAssertTrue(hit("https://doubleclick.net/x"))
        XCTAssertTrue(hit("https://ad.doubleclick.net/x"))
        XCTAssertTrue(hit("https://stats.g.doubleclick.net:443/x"))
        XCTAssertFalse(hit("https://notdoubleclick.net/x"))
        XCTAssertFalse(hit("https://example.com/doubleclick.net/x"))
    }

    func testDefaultsOnUntilTurnedOff() {
        let defaults = UserDefaults(suiteName: "shield-\(UUID())")!
        XCTAssertTrue(ContentBlockerRules.isEnabled(defaults))
        defaults.set(false, forKey: ContentBlockerRules.preferenceKey)
        XCTAssertFalse(ContentBlockerRules.isEnabled(defaults))
    }

    @MainActor
    func testRuleListCompilesInWebKit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try XCTUnwrap(WKContentRuleListStore(url: dir))
        let done = expectation(description: "compiled")
        store.compileContentRuleList(forIdentifier: "test", encodedContentRuleList: ContentBlockerRules.encodedRules()) { list, error in
            XCTAssertNil(error)
            XCTAssertNotNil(list)
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
    }
}

final class BrowserShieldTests: XCTestCase {
    let page = URL(string: "https://news.example.co.uk/story")!

    func testPopups() {
        XCTAssertEqual(BrowserShield.popup(url: nil, opener: page, userGesture: false), .block(.noGesture))
        XCTAssertEqual(BrowserShield.popup(url: nil, opener: page, userGesture: true), .allow)
        XCTAssertEqual(BrowserShield.popup(url: URL(string: "https://popads.net/x"), opener: page, userGesture: true, linkActivated: true), .block(.adNetwork))
        XCTAssertEqual(BrowserShield.popup(url: URL(string: "https://img.example.co.uk/x"), opener: page, userGesture: false), .allow)
        XCTAssertEqual(BrowserShield.popup(url: URL(string: "itms-apps://app"), opener: page, userGesture: true), .block(.scheme))
    }

    /// P0-A: a click on a hijack overlay still can't spawn a cross-site scripted popup; a real link can.
    func testScriptedCrossSitePopupBlockedEvenAfterClick() {
        let ad = URL(string: "https://random-ad-domain.xyz/landing")
        XCTAssertEqual(BrowserShield.popup(url: ad, opener: page, userGesture: false), .block(.scriptedPopup))
        XCTAssertEqual(BrowserShield.popup(url: ad, opener: page, userGesture: true), .block(.scriptedPopup))
        XCTAssertEqual(BrowserShield.popup(url: ad, opener: page, userGesture: true, linkActivated: true), .allow)
        XCTAssertEqual(BrowserShield.popup(url: URL(string: "https://doubleclick.net/c"), opener: page,
                                           userGesture: true), .block(.adNetwork))
        XCTAssertEqual(BrowserShield.popup(url: URL(string: "https://doubleclick.net/c"), opener: page,
                                           userGesture: true, linkActivated: true), .allow)
    }

    /// P0-A': a blank popup's first navigation may only reach a sign-in provider or the opener's site.
    func testBlankThenNavigatePopunder() {
        XCTAssertEqual(BrowserShield.blankPopupTarget(url: URL(string: "https://ad.xyz/win"), opener: page), .block(.scriptedPopup))
        XCTAssertEqual(BrowserShield.blankPopupTarget(url: URL(string: "https://popads.net/x"), opener: page), .block(.adNetwork))
        XCTAssertEqual(BrowserShield.blankPopupTarget(url: URL(string: "https://accounts.google.com/o/oauth2/v2/auth"), opener: page), .allow)
        XCTAssertEqual(BrowserShield.blankPopupTarget(url: URL(string: "https://appleid.apple.com/auth/authorize"), opener: page), .allow)
        XCTAssertEqual(BrowserShield.blankPopupTarget(url: URL(string: "https://login.example.co.uk/sso"), opener: page), .allow)
        XCTAssertEqual(BrowserShield.blankPopupTarget(url: URL(string: "about:blank"), opener: page), .allow)
    }

    func testTikTokAndCustomPopupAllowlist() {
        let tiktok = URL(string: "https://www.tiktok.com/@creator/video/123456")
        let tiktokShort = URL(string: "https://vm.tiktok.com/ZM12345/")
        // Built-in TikTok allowlist opens on a user gesture, still blocks background popunders.
        XCTAssertEqual(BrowserShield.popup(url: tiktok, opener: page, userGesture: true), .allow)
        XCTAssertEqual(BrowserShield.popup(url: tiktokShort, opener: page, userGesture: true), .allow)
        XCTAssertEqual(BrowserShield.popup(url: tiktok, opener: page, userGesture: false), .block(.scriptedPopup))

        // Custom allowlist allows target or opener domains on user gesture, never popup ad networks.
        let custom = ["instagram.com", "reddit.com"]
        let ig = URL(string: "https://www.instagram.com/reel/abc/")
        XCTAssertEqual(BrowserShield.popup(url: ig, opener: page, userGesture: true), .block(.scriptedPopup))
        XCTAssertEqual(BrowserShield.popup(url: ig, opener: page, userGesture: true, allowedHosts: custom), .allow)
        XCTAssertEqual(BrowserShield.popup(url: ig, opener: page, userGesture: false, allowedHosts: custom), .block(.scriptedPopup))
        XCTAssertEqual(BrowserShield.popup(url: URL(string: "https://popads.net/x"), opener: page, userGesture: true, allowedHosts: ["popads.net"]), .block(.adNetwork))

        // Exempt (local/tailnet) openers allow normal web links on user gesture, still block popup ad networks.
        let tailnet = URL(string: "https://messages.tail1234.ts.net/")
        XCTAssertEqual(BrowserShield.popup(url: ig, opener: tailnet, userGesture: true, openerExempt: true), .allow)
        XCTAssertEqual(BrowserShield.popup(url: ig, opener: tailnet, userGesture: false, openerExempt: true), .block(.scriptedPopup))
        XCTAssertEqual(BrowserShield.popup(url: URL(string: "https://popads.net/x"), opener: tailnet, userGesture: true, openerExempt: true), .block(.adNetwork))

        // Normalization & UserDefaults persistence for ShieldsSettings.popupAllowlist.
        let suite = UserDefaults(suiteName: "popup-allowlist-\(UUID())")!
        XCTAssertEqual(ShieldsSettings.normalizeHost("https://VM.TikTok.com/abc?x=1"), "vm.tiktok.com")
        XCTAssertEqual(ShieldsSettings.normalizeHost("*.Reddit.com"), "reddit.com")
        XCTAssertNil(ShieldsSettings.normalizeHost("not a host"))
        XCTAssertNil(ShieldsSettings.normalizeHost("   "))
        let saved = ShieldsSettings.setPopupAllowlist(["https://Instagram.com/reel/1", "reddit.com", "instagram.com"], suite)
        XCTAssertEqual(saved, ["instagram.com", "reddit.com"])
        XCTAssertEqual(ShieldsSettings.popupAllowlist(suite), ["instagram.com", "reddit.com"])
        XCTAssertEqual(ShieldsSettings.addPopupAllowedHost("youtube.com", suite), ["instagram.com", "reddit.com", "youtube.com"])
        XCTAssertEqual(ShieldsSettings.removePopupAllowedHost("reddit.com", suite), ["instagram.com", "youtube.com"])
    }

    func testTypedRequestMatchesWebKitNormalization() {
        XCTAssertTrue(BrowserShield.sameRequest(URL(string: "https://github.com/"), URL(string: "https://github.com")))
        XCTAssertTrue(BrowserShield.sameRequest(URL(string: "https://example.com/a/b"), URL(string: "HTTPS://Example.COM/a/./b")))
        XCTAssertFalse(BrowserShield.sameRequest(URL(string: "https://ad.xyz/"), URL(string: "https://github.com")))
        XCTAssertFalse(BrowserShield.sameRequest(nil, nil))
    }

    func testR18FreestarHostsAndBonjourSwitch() throws {
        XCTAssertTrue(ContentBlockerRules.adDomains.contains("pub.network"))
        XCTAssertTrue(ContentBlockerRules.adDomains.contains("freestar.io"))
        let off = try Config.decode(Data(#"{"discovery":{"bonjour":false}}"#.utf8))
        XCTAssertEqual(off.discovery?.bonjour, false)
        XCTAssertNil(try Config.decode(Data("{}".utf8)).discovery)
    }

    func testBonjourSwitchHoldsWhenAnotherSectionIsInvalid() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bonjour-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"discovery":{"bonjour":false},"hosts":"not-a-list"}"#.utf8)
            .write(to: dir.appendingPathComponent(Config.fileName))
        XCTAssertNil(try? Config.load(at: dir), "strict load fails on the bad section")
        XCTAssertEqual(Config.loadResilient(at: dir).config.discovery?.bonjour, false)
    }

    func testSignInPopupsAlwaysOpen() {
        for url in ["https://accounts.google.com/o/oauth2/auth", "https://github.com/login/oauth/authorize",
                    "https://appleid.apple.com/auth/authorize", "https://login.microsoftonline.com/common"] {
            XCTAssertEqual(BrowserShield.popup(url: URL(string: url), opener: page, userGesture: false), .allow, url)
            XCTAssertEqual(BrowserShield.navigation(url: URL(string: url), current: page, sourceHost: "ads.other.com",
                                                    sourceIsMainFrame: false, userGesture: false), .allow, url)
        }
    }

    func testRedirects() {
        let hijack = BrowserShield.navigation(url: URL(string: "https://scam.biz/win"), current: page,
                                              sourceHost: "ads.adframe.com", sourceIsMainFrame: false, userGesture: false)
        XCTAssertEqual(hijack, .block(.frameHijack))
        // P0-B: a click inside the ad frame doesn't license `top.location = ad`; only a real target=_top link does.
        XCTAssertEqual(BrowserShield.navigation(url: URL(string: "https://scam.biz/win"), current: page,
                                                sourceHost: "ads.adframe.com", sourceIsMainFrame: false, userGesture: true),
                       .block(.frameHijack))
        XCTAssertEqual(BrowserShield.navigation(url: URL(string: "https://scam.biz/win"), current: page,
                                                sourceHost: "ads.adframe.com", sourceIsMainFrame: false, userGesture: true,
                                                linkActivated: true), .allow)
        XCTAssertEqual(BrowserShield.navigation(url: URL(string: "https://news.example.co.uk/next"), current: page,
                                                sourceHost: "ads.adframe.com", sourceIsMainFrame: false, userGesture: false), .allow)
        XCTAssertEqual(BrowserShield.navigation(url: URL(string: "https://other.com/"), current: page,
                                                sourceHost: "news.example.co.uk", sourceIsMainFrame: true, userGesture: false), .allow)
        XCTAssertEqual(BrowserShield.navigation(url: URL(string: "https://popads.net/"), current: page,
                                                sourceHost: nil, sourceIsMainFrame: true, userGesture: true), .block(.adNetwork))
        XCTAssertEqual(BrowserShield.navigation(url: URL(string: "itms-apps://x"), current: page,
                                                sourceHost: nil, sourceIsMainFrame: true, userGesture: false), .block(.scheme))
    }

    func testSite() {
        XCTAssertEqual(BrowserShield.site("news.bbc.co.uk"), "bbc.co.uk")
        XCTAssertEqual(BrowserShield.site("a.b.github.com"), "github.com")
        XCTAssertTrue(BrowserShield.sameSite("www.github.com", "gist.github.com"))
    }
}

final class URLInputParserTests: XCTestCase {
    func parsed(_ s: String) -> URLInputParser.Result? { URLInputParser.parse(s) }

    func testAddresses() {
        XCTAssertEqual(parsed("github.com"), .url(URL(string: "https://github.com")!))
        XCTAssertEqual(parsed("x.com/dhh"), .url(URL(string: "https://x.com/dhh")!))
        XCTAssertEqual(parsed("100.64.0.1:8080"), .url(URL(string: "http://100.64.0.1:8080")!))
        XCTAssertEqual(parsed("100.64.0.1:8080/v1/status"), .url(URL(string: "http://100.64.0.1:8080/v1/status")!))
        XCTAssertEqual(parsed("127.0.0.1"), .url(URL(string: "http://127.0.0.1")!))
        XCTAssertEqual(parsed("localhost:3000/admin"), .url(URL(string: "http://localhost:3000/admin")!))
        XCTAssertEqual(parsed("about:blank"), .url(URL(string: "about:blank")!))
        XCTAssertEqual(parsed("github.com/search?q=a+b&x=1#top"), .url(URL(string: "https://github.com/search?q=a+b&x=1#top")!))
        XCTAssertEqual(parsed("github.com/rails/rails"), .url(URL(string: "https://github.com/rails/rails")!))
        XCTAssertEqual(parsed("localhost:3000"), .url(URL(string: "http://localhost:3000")!))
        XCTAssertEqual(parsed("192.168.1.2:8080/x"), .url(URL(string: "http://192.168.1.2:8080/x")!))
        XCTAssertEqual(parsed("  https://example.org/a?b=1 "), .url(URL(string: "https://example.org/a?b=1")!))
        XCTAssertEqual(parsed("mybox:8000"), .url(URL(string: "http://mybox:8000")!))
    }

    func testWordsSearchGoogle() throws {
        for text in ["rails 8 docs", "github", "youtube", "omarchy", "4.6", "v4.6", "v1.2", "foo:bar", "file.7z", "#1"] {
            guard case .search(let url)? = parsed(text) else { return XCTFail(text) }
            XCTAssertEqual(url.host, "www.google.com", text)
            XCTAssertEqual(url.path, "/search", text)
        }
        XCTAssertNil(parsed("   "))
        XCTAssertNil(parsed("? "))
    }

    func testQuestionMarkForcesSearch() {
        XCTAssertEqual(parsed("? github.com"), .search(URL(string: "https://www.google.com/search?q=github.com")!))
        XCTAssertEqual(parsed("?localhost:3000"), .search(URL(string: "https://www.google.com/search?q=localhost%3A3000")!))
    }

    func testSpecialCharactersArePercentEncoded() throws {
        let result = try XCTUnwrap(parsed("c++ & rust 100% #1"))
        XCTAssertEqual(result, .search(URL(string: "https://www.google.com/search?q=c%2B%2B%20%26%20rust%20100%25%20%231")!))
        let q = try XCTUnwrap(URLComponents(url: result.url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value)
        XCTAssertEqual(q, "c++ & rust 100% #1")
        XCTAssertEqual(parsed("a=b?c"), .search(URL(string: "https://www.google.com/search?q=a%3Db%3Fc")!))
    }

    func testOtherEngines() throws {
        guard case .search(let d)? = URLInputParser.parse("swift actors", engine: .duckDuckGo) else { return XCTFail() }
        XCTAssertEqual(d.absoluteString, "https://duckduckgo.com/?q=swift%20actors")
        guard case .search(let k)? = URLInputParser.parse("swift", engine: .kagi) else { return XCTFail() }
        XCTAssertEqual(k.absoluteString, "https://kagi.com/search?q=swift")
    }

    func testEnginePreference() {
        let defaults = UserDefaults(suiteName: "engine-\(UUID())")!
        XCTAssertEqual(URLInputParser.engine(defaults), .google)
        defaults.set("kagi", forKey: URLInputParser.enginePreferenceKey)
        XCTAssertEqual(URLInputParser.engine(defaults), .kagi)
    }
}

final class WebHistorySwipeTests: XCTestCase {
    func run(_ xs: [CGFloat], y: CGFloat = 0, start: TimeInterval = 10, machine: inout WebHistorySwipeMachine,
             back: Bool = true, forward: Bool = true, left: Bool = true, right: Bool = true) -> WebHistorySwipeMachine.Output {
        machine.begin(now: start, atLeftEdge: left, atRightEdge: right, canGoBack: back, canGoForward: forward)
        for x in xs { _ = machine.update(translation: CGPoint(x: x, y: y)) }
        return machine.end(now: start)
    }

    func testThresholdAndDirection() {
        var m = WebHistorySwipeMachine()
        XCTAssertEqual(run([10, 30, 59], machine: &m).fire, nil)
        XCTAssertEqual(run([10, 40, 70], start: 20, machine: &m).fire, .back)
        XCTAssertEqual(run([-10, -40, -70], start: 30, machine: &m).fire, .forward)
    }

    func testCooldownAllowsOnePagePerFlick() {
        var m = WebHistorySwipeMachine()
        XCTAssertEqual(run([80], machine: &m).fire, .back)
        XCTAssertNil(run([80], start: 10.2, machine: &m).fire)
        XCTAssertEqual(run([80], start: 10.5, machine: &m).fire, .back)
    }

    func testVerticalScrollNeverNavigates() {
        var m = WebHistorySwipeMachine()
        XCTAssertNil(run([20, 80], y: 30, machine: &m).fire) // |dx| must beat 2.5×|dy| at axis lock
    }

    func testEdgesAndHistoryGate() {
        var m = WebHistorySwipeMachine()
        XCTAssertNil(run([80], machine: &m, left: false).fire)
        XCTAssertNil(run([80], start: 20, machine: &m, back: false).fire)
        XCTAssertNil(run([-80], start: 30, machine: &m, right: false).fire)
    }

    /// P0-C: an inner scroller / map / canvas app that takes the sideways wheel owns the gesture.
    func testPageScrollSuppressesNavigation() {
        var m = WebHistorySwipeMachine()
        m.begin(now: 10, atLeftEdge: true, atRightEdge: true, canGoBack: true, canGoForward: true)
        _ = m.update(translation: CGPoint(x: 30, y: 0))
        XCTAssertTrue(m.pageScrolled(now: 10.05))
        XCTAssertNil(m.update(translation: CGPoint(x: 90, y: 0)).indicator)
        XCTAssertNil(m.end(now: 10.1).fire)
        // The page reported first (wheel events precede the pan recognizer): still the page's.
        m.pageScrolled(now: 20)
        XCTAssertNil(run([80], start: 20.1, machine: &m).fire)
        // Pure overscroll later navigates.
        XCTAssertEqual(run([80], start: 20.5, machine: &m).fire, .back)
    }

    func testIndicatorProgress() {
        var m = WebHistorySwipeMachine()
        m.begin(now: 0, atLeftEdge: true, atRightEdge: true, canGoBack: true, canGoForward: false)
        XCTAssertNil(m.update(translation: CGPoint(x: 10, y: 0)).indicator)
        let out = m.update(translation: CGPoint(x: 30, y: 0))
        XCTAssertEqual(out.indicator, .back)
        XCTAssertEqual(out.progress, 0.5, accuracy: 0.001)
        XCTAssertNil(m.update(translation: CGPoint(x: -30, y: 0)).indicator) // no forward history
    }
}

final class BrowserMiscPolicyTests: XCTestCase {
    func testBellNotificationsDefaultOff() {
        let defaults = UserDefaults(suiteName: "bell-\(UUID())")!
        XCTAssertFalse(TerminalBellPolicy.notifies(defaults))
        defaults.set(true, forKey: TerminalBellPolicy.preferenceKey)
        XCTAssertTrue(TerminalBellPolicy.notifies(defaults))
    }

    func testPlainTileNavigatesCrossHostLinksInPlace() {
        let here = URL(string: "https://example.org/")!
        let there = URL(string: "https://example.net/")!
        XCTAssertEqual(BrowserLinkPolicy.decide(url: there, current: here, newWindow: false, mainFrame: true,
                                                userLink: true, commandClick: false, appTile: false), .allow)
        XCTAssertEqual(BrowserLinkPolicy.decide(url: there, current: here, newWindow: false, mainFrame: true,
                                                userLink: true, commandClick: false, appTile: true), .openTile)
        XCTAssertEqual(BrowserLinkPolicy.decide(url: there, current: here, newWindow: false, mainFrame: true,
                                                userLink: true, commandClick: true, appTile: false), .openTile)
    }
}
