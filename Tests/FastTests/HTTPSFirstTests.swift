import AppKit
import Foundation
import Testing
import WebKit
@testable import Fast

/// Always use secure connections (HTTPSFirst.swift): which requests go to
/// https, which failures stop for a word from you, and the stop itself on a
/// real WebKit page.
@MainActor @Suite(.serialized)
struct HTTPSFirstTests {
    private func secure(_ address: String, _ method: String = "GET") -> String? {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = method
        return HTTPSFirst.secure(request)?.absoluteString
    }

    private func set(_ on: Bool, privateToo: Bool = false) {
        Store.settings.set(on, forKey: HTTPSFirst.key)
        Store.settings.set(privateToo, forKey: HTTPSFirst.privateKey)
        HTTPSFirst.reset()
    }

    private func unset() {
        Store.settings.removeObject(forKey: HTTPSFirst.key)
        Store.settings.removeObject(forKey: HTTPSFirst.privateKey)
        HTTPSFirst.reset()
    }

    @Test func offByDefaultAndEverythingStaysAsAsked() {
        unset()
        #expect(!HTTPSFirst.on)
        #expect(secure("http://example.com/") == nil)
    }

    @Test func aPublicPageGoesToHttpsAndTheRestStays() {
        set(true)
        defer { unset() }
        #expect(secure("http://example.com/a?b=1#c") == "https://example.com/a?b=1#c")
        #expect(secure("http://example.com:80/") == "https://example.com/")
        #expect(secure("http://example.com:8080/") == "https://example.com:8080/")
        #expect(secure("https://example.com/") == nil)
        #expect(secure("http://example.com/", "POST") == nil)
        for local in ["http://localhost:3000/", "http://127.0.0.1/", "http://[::1]/", "http://192.168.1.1/", "http://nas.local/"] {
            #expect(secure(local) == nil, "\(local)")
        }
    }

    @Test func privateSitesOnlyWhenAskedAndThisMacNever() {
        set(true, privateToo: true)
        defer { unset() }
        #expect(secure("http://192.168.1.1/") == "https://192.168.1.1/")
        #expect(secure("http://nas.local/") == "https://nas.local/")
        #expect(secure("http://localhost:3000/") == nil)
        #expect(secure("http://127.0.0.1/") == nil)
    }

    @Test func goingOnExcusesThatHostAlone() {
        set(true)
        defer { unset() }
        HTTPSFirst.admit("Old.example.com")
        #expect(secure("http://old.example.com/again") == nil)
        #expect(secure("http://example.com/") != nil)
        #expect(secure("http://www.old.example.com/") != nil)
    }

    @Test func aMissingNameOrNetworkSaysNothingOfHttps() {
        for code in [NSURLErrorSecureConnectionFailed, NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorServerCertificateUntrusted] {
            #expect(HTTPSFirst.refused(domain: NSURLErrorDomain, code: code))
        }
        for code in [NSURLErrorCannotFindHost, NSURLErrorNotConnectedToInternet, NSURLErrorCancelled] {
            #expect(!HTTPSFirst.refused(domain: NSURLErrorDomain, code: code))
        }
        for code in [-102, -107, -118, -202] { #expect(HTTPSFirst.refused(domain: "net", code: code)) }
        for code in [-3, -105, -106] { #expect(!HTTPSFirst.refused(domain: "net", code: code)) }
    }

    // MARK: - a real page

    /// A plain http server on this Mac's own address on the network, which
    /// is a private site and not this Mac's loopback. Nil with no network.
    private final class Site {
        let server = Process()
        let base: String
        init?() throws {
            guard let address = Self.address() else { return nil }
            let script = """
            import http.server, sys
            class Page(http.server.BaseHTTPRequestHandler):
                def log_message(self, *_): pass
                def do_GET(self):
                    body = b"<title>In the clear</title><p>plain</p>"
                    self.send_response(200)
                    self.send_header("Content-Type", "text/html")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
            server = http.server.ThreadingHTTPServer((sys.argv[1], 0), Page)
            print(server.server_port, flush=True)
            server.serve_forever()
            """
            let said = Pipe()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.arguments = ["-I", "-c", script, address]
            server.standardOutput = said
            server.standardError = FileHandle.nullDevice
            try server.run()
            let line = String(decoding: said.fileHandleForReading.availableData, as: UTF8.self)
            base = "http://\(address):\(line.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        deinit { if server.isRunning { server.terminate() } }

        static func address() -> String? {
            var list: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&list) == 0 else { return nil }
            defer { freeifaddrs(list) }
            for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
                guard let at = entry?.pointee.ifa_addr, at.pointee.sa_family == UInt8(AF_INET) else { continue }
                var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(at, socklen_t(at.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let host = String(cString: name)
                if LocalNetwork.space(of: host) == .local, !host.hasPrefix("169.254.") { return host }
            }
            return nil
        }
    }

    private func withTab(privateToo: Bool = true, _ check: (Browser, Fast.Tab, PageView, String) async throws -> Void) async throws {
        guard let site = try Site() else { return }
        _ = NSApplication.shared
        set(true, privateToo: privateToo)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer {
            for tab in browser.tabs + browser.outside { tab.built?.stopLoading() }
            browser.letGo()
            browser.dozing?.invalidate()
            browser.stuck.timer?.invalidate()
            browser.pressure?.cancel()
            if let id = browser.windowID {
                try? FileManager.default.removeItem(at: Store.file("session-window-\(id.uuidString).json"))
            }
        }
        let tab = Fast.Tab(shy: true, factory: .webKitOnly)
        browser.prepare(tab)
        browser.lay([tab])
        browser.activeID = tab.id
        tab.go(to: URL(string: "about:blank")!)
        try await check(browser, tab, requireNativeWebKitFixture(tab, "HTTPSFirstTests"), site.base)
        withExtendedLifetime(site) {}
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(nanoseconds: 50_000_000) }
    }

    @Test func aSiteWithoutHttpsStopsAndGoingOnOpensIt() async throws {
        try await withTab { _, tab, web, base in
            let url = URL(string: base + "/page?q=1")!
            tab.go(to: url)
            try await wait { tab.insecure != nil }
            let insecure = try #require(tab.insecure)
            #expect(insecure.url == url)
            #expect(tab.address == url)
            #expect(tab.failure == nil)
            #expect(web.url != url)

            tab.continuePastInsecure()
            try await wait { web.url == url && !web.isLoading }
            #expect(web.url == url)
            #expect(tab.insecure == nil)
            #expect(tab.failure == nil)
        }
    }

    /// A link on a page: Go Back keeps the page it was on.
    @Test func aLinkStopsAndGoBackKeepsThePage() async throws {
        try await withTab { browser, tab, web, base in
            let here = URL(string: "https://example.com/here")!
            web.loadHTMLString("<title>Where you were</title><p>here</p>", baseURL: here)
            try await wait { web.url == here && !web.isLoading && !tab.title.isEmpty }
            _ = try await tab.page.fixtureExpression("location.href = '\(base)/next'; 0")
            try await wait { tab.insecure != nil }
            try #require(tab.insecure != nil)

            tab.backFromInsecure()
            #expect(tab.insecure == nil)
            #expect(tab.address == here)
            #expect(tab.title == "Where you were")
            #expect(browser.tabs.contains { $0 === tab })
            #expect(web.url == here)
        }
    }

    @Test func aPrivateSiteOpensAsAskedWhenOnlyPublicOnesWarn() async throws {
        try await withTab(privateToo: false) { _, tab, web, base in
            let url = URL(string: base + "/")!
            tab.go(to: url)
            try await wait { web.url == url && !web.isLoading }
            #expect(web.url == url)
            #expect(tab.insecure == nil)
        }
    }

    /// The upgraded address answers by sending the tab back to http: stopped,
    /// not sent round for ever. A second click on the link starts over.
    @Test func aRedirectBackToHttpStops() throws {
        set(true)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let tab = Fast.Tab(shy: true, factory: .webKitOnly)
        browser.prepare(tab)
        func ask(_ kind: PageAction.Kind, redirect: Bool = false) -> Bool {
            browser.upgrading(tab, PageAction(request: URLRequest(url: URL(string: "http://loop.example/")!), kind: kind,
                                              targetIsMainFrame: true, source: nil, modifierFlags: [], buttonNumber: 0,
                                              shouldPerformDownload: false, userInitiated: false, redirect: redirect))
        }
        #expect(ask(.linkActivated))
        #expect(ask(.linkActivated))
        // The page's own script asking twice is no redirect either.
        #expect(ask(.other))
        #expect(tab.insecure == nil)
        #expect(!ask(.other, redirect: true))
        #expect(tab.insecure?.host == "loop.example")
    }

    /// A name typed bare that has no https: the warning, not a quiet http page.
    @Test func aTypedNameWithoutHttpsStopsInsteadOfFallingBack() {
        set(true)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let https = URL(string: "https://old.example/")!
        func fails(_ code: Int, domain: String = NSURLErrorDomain) -> InsecureSite? {
            let tab = Fast.Tab(shy: true, factory: .webKitOnly)
            browser.prepare(tab)
            tab.httpNavigation = HTTPNavigation(input: "old.example", destination: https)
            _ = browser.stopInsecure(tab, failed: https, domain: domain, code: code)
            return tab.insecure
        }
        #expect(fails(NSURLErrorCannotConnectToHost)?.url.absoluteString == "http://old.example/")
        #expect(fails(-102, domain: "net")?.url.absoluteString == "http://old.example/")
        // https answered, with a certificate to look at: the Untrusted page's.
        #expect(fails(NSURLErrorServerCertificateUntrusted) == nil)
        #expect(fails(-202, domain: "net") == nil)
        #expect(fails(NSURLErrorCannotFindHost) == nil)
    }

    /// Chromium names a refused certificate's host and port, never the path,
    /// and tells of the load's end after it: one warning, over its own error page.
    @Test func aCertificateRefusedAfterAnUpgradeStops() throws {
        set(true)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let http = URL(string: "http://bad.example/deep/page?q=1")!
        func certificate(_ host: String, _ port: Int = 443) -> PageCertificate {
            PageCertificate(host: host, port: port, exception: nil, why: "", names: "")
        }
        func upgraded() -> Fast.Tab {
            let tab = Fast.Tab(shy: true, factory: .webKitOnly)
            browser.prepare(tab)
            tab.upgrades["https://bad.example/deep/page?q=1"] = http
            return tab
        }
        let tab = upgraded()
        #expect(browser.stopInsecure(tab, refused: certificate("bad.example")))
        #expect(tab.insecure == InsecureSite(host: "bad.example", url: http))
        #expect(browser.stopInsecure(tab, failed: URL(string: "https://bad.example/deep/page?q=1")!, domain: "net", code: -20))
        #expect(!browser.stopInsecure(upgraded(), refused: certificate("other.example")))
        #expect(!browser.stopInsecure(upgraded(), refused: certificate("bad.example", 8443)))
    }

    /// WebKit's own upgrade, a window.open window's, fails naming the http address.
    @Test func webKitsOwnUpgradeFailingStops() throws {
        set(true)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let tab = Fast.Tab(shy: true, factory: .webKitOnly)
        browser.prepare(tab)
        let http = URL(string: "http://old.example/a")!
        tab.upgrades["https://old.example/a"] = http
        #expect(browser.stopInsecure(tab, failed: http, domain: "WebKitErrorDomain", code: 305))
        #expect(tab.insecure == InsecureSite(host: "old.example", url: http))
    }

    /// Chromium upgrades a public site by itself before Browser is asked: the
    /// first hop still says http, so its failure is told as any other upgrade's,
    /// and a site gone on with goes back to http.
    @Test func chromiumsOwnUpgradeIsKnownByItsFirstHop() throws {
        set(true)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let tab = Fast.Tab(shy: true, factory: PageEngineFactory(kinds: [.chromium]) { tab, _ in ChromiumPage(tab: tab) })
        browser.prepare(tab)
        let page = try #require(tab.page as? ChromiumPage)
        let http = URL(string: "http://old.example/a?b=1")!, https = URL(string: "https://old.example/a?b=1")!
        func asks(_ url: URL) -> Bool {
            browser.upgrading(tab, PageAction(request: URLRequest(url: url), kind: .other, targetIsMainFrame: true, source: nil,
                                              modifierFlags: [], buttonNumber: 0, shouldPerformDownload: false, userInitiated: false))
        }
        // A link to https is no upgrade, and its failure offers no http.
        page.hop(https)
        #expect(asks(https))
        #expect(!browser.stopInsecure(tab, failed: https, domain: "net", code: -102))

        page.hop(http)
        page.hop(https)
        #expect(asks(https))
        #expect(page.secured(URLRequest(url: https)) == nil)
        #expect(browser.stopInsecure(tab, failed: https, domain: "net", code: -102))
        #expect(tab.insecure == InsecureSite(host: "old.example", url: http))

        HTTPSFirst.admit("old.example")
        #expect(page.secured(URLRequest(url: https)) == http)
        page.hop(URL(string: "https://old.example/other")!)
        #expect(page.secured(URLRequest(url: URL(string: "https://old.example/other")!)) == nil)
    }

    /// A load that takes another's place, or Stop, ends what the first was
    /// waiting for: its look at the port must not stop the new one.
    @Test func anotherLoadForgetsTheOneBefore() {
        set(true)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let tab = Fast.Tab(shy: true, factory: .webKitOnly)
        browser.prepare(tab)
        _ = tab.page
        func ask(_ url: String, _ kind: PageAction.Kind = .other, redirect: Bool = false) {
            #expect(browser.upgrading(tab, PageAction(request: URLRequest(url: URL(string: url)!), kind: kind,
                                                      targetIsMainFrame: true, source: nil, modifierFlags: [], buttonNumber: 0,
                                                      shouldPerformDownload: false, userInitiated: false, redirect: redirect)))
        }
        ask("http://slow.example/")
        // The upgrade's own load, then a redirect of it.
        ask("https://slow.example/")
        ask("https://slow.example/next", redirect: true)
        #expect(tab.upgrades.count == 1)
        ask("https://other.example/")
        #expect(tab.upgrades.isEmpty)
        ask("http://slow.example/")
        ask("http://slow.example/old", .backForward)
        #expect(tab.upgrades.isEmpty)
        ask("http://slow.example/")
        tab.stop()
        #expect(tab.upgrades.isEmpty)
    }

    /// A step back that has to be fetched again is fetched as it was.
    @Test func aStepBackStaysOnHttp() async throws {
        try await withTab { _, tab, web, base in
            Store.settings.set(false, forKey: HTTPSFirst.key)
            for path in ["/old", "/next"] {
                tab.go(to: URL(string: base + path)!)
                try await wait { web.url?.path == path && !web.isLoading && web.title == "In the clear" }
            }
            await web.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
            Store.settings.set(true, forKey: HTTPSFirst.key)
            web.goBack()
            try await wait { web.url?.path == "/old" && !web.isLoading }
            #expect(web.backForwardList.currentItem?.url.absoluteString == base + "/old")
            #expect(tab.failure == nil)
            #expect(tab.insecure == nil)
            // Fetched, not a page WebKit had kept.
            let type = try await web.evaluateJavaScript("performance.getEntriesByType('navigation')[0].type") as? String
            #expect(type == "back_forward")
        }
    }

    /// A Peek's first load goes on without being asked of Browser: its port
    /// is looked at all the same.
    @Test func aHeldLoadIsWatchedToo() async throws {
        set(true, privateToo: true)
        defer { unset() }
        // Takes a connection and never says a word, as a port that drops what it is sent.
        guard let address = Site.address() else { return }
        let silent = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(silent) }
        var at = sockaddr_in()
        at.sin_family = sa_family_t(AF_INET)
        at.sin_addr.s_addr = inet_addr(address)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let port: UInt16? = withUnsafeMutablePointer(to: &at) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(silent, $0, size) == 0 && listen(silent, 8) == 0 && getsockname(silent, $0, &size) == 0
            }
        } ? UInt16(bigEndian: at.sin_port) : nil
        let url = "http://\(address):\(try #require(port))/story"
        let factory = PageEngineFactory(kinds: [.chromium]) { tab, _ in ChromiumPage(tab: tab) }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let source = Fast.Tab(shy: true, engine: .chromium, factory: factory), child = Fast.Tab(shy: true, engine: .chromium, factory: factory)
        for tab in [source, child] { browser.prepare(tab) }
        let page = try #require(child.page as? ChromiumPage)
        page.events = browser
        page.popupBackSource = source
        source.peek = child
        page.receiveAction(["request": .string("held"), "url": .string(url), "transition": .number(0), "gesture": .bool(true)])
        #expect(child.upgrades.count == 1)
        try await wait { child.insecure != nil }
        #expect(child.insecure?.url.absoluteString == url)
    }

    /// After Go Back, another link on the same host is its own page.
    @Test func aStopForgetsWhatTheLoadAsked() {
        set(true)
        defer { unset() }
        let browser = Browser(windowID: UUID())
        defer { browser.letGo() }
        let tab = Fast.Tab(shy: true, factory: .webKitOnly)
        browser.prepare(tab)
        tab.upgrades["https://bad.example/one"] = URL(string: "http://bad.example/one")!
        let refused = PageCertificate(host: "bad.example", port: 443, exception: nil, why: "", names: "")
        #expect(browser.stopInsecure(tab, refused: refused))
        #expect(tab.upgrades.isEmpty)
    }
}
