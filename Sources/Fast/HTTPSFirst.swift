import Foundation

// Always use secure connections, opt-in (Settings › Privacy), as Chrome's
// setting of the same name does on both engines: a page asked for over http
// is asked for over https instead, and a site that has no https is stopped
// for a word from you, in the tab, before anything is sent in the clear.
// Going on keeps the site until Yab quits.
//
// Browser's navigation policy notes the upgrade and each engine makes it:
// Chromium in the held request, WebKit by loading the https address anew,
// or natively in a window.open window, which a new load would cut from its
// opener. Every hop of a redirect is asked about, so a secure site sending
// the tab on to http is held to the same rule.
//
// What stays as asked: this Mac's own servers, a form's POST, frames and
// what a page loads, and in WebKit a step back to a page already seen.

/// The site Yab stopped for, for the page that stands in its place.
struct InsecureSite: Equatable {
    let host: String
    /// The http address, for going on.
    let url: URL
}

@MainActor
enum HTTPSFirst {
    /// Settings' own keys, read by @AppStorage (Settings › Privacy).
    static let key = "https.first"
    /// Sites on this network too, not only public ones.
    static let privateKey = "https.first.private"

    static var on: Bool { Store.settings.bool(forKey: key) }

    /// Where a page's request goes instead, or nil to leave it as it is.
    static func secure(_ request: URLRequest) -> URL? {
        guard on, (request.httpMethod ?? "GET").uppercased() == "GET",
              let url = request.url, url.scheme?.lowercased() == "http",
              let host = url.host()?.lowercased(), !host.isEmpty, !admitted.contains(host),
              LocalNetwork.space(of: host) != .loopback,
              Store.settings.bool(forKey: privateKey) || !LocalNetwork.isHome(host) else { return nil }
        return https(url)
    }

    /// The same page over https.
    nonisolated static func https(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "https"
        // http's own port; https is looked for on its own, 443.
        if parts.port == 80 { parts.port = nil }
        return parts.url
    }

    /// Whether a failure says the site has no working https. A name that
    /// isn't found, or a Mac that is offline, says nothing about it.
    nonisolated static func refused(domain: String, code: Int) -> Bool {
        switch domain {
        case NSURLErrorDomain:
            return ![NSURLErrorCancelled, NSURLErrorNotConnectedToInternet,
                     NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed].contains(code)
        // Aborted, blocked by a list, network changed, offline, no such name.
        case "net": return ![-3, -20, -21, -105, -106, -137].contains(code)
        // WebKit's own upgrade: a redirect loop, and an address it won't upgrade.
        case "WebKitErrorDomain": return [304, 305].contains(code)
        default: return false
        }
    }

    /// The sites gone on with, until Yab quits.
    private static var admitted: Set<String> = []
    static func admit(_ host: String) { admitted.insert(host.lowercased()) }
    static func admits(_ url: URL) -> Bool { on && url.host().map { admitted.contains($0.lowercased()) } == true }
    /// Nothing gone on with, as at a launch (tests).
    static func reset() { admitted = [] }

    /// How long https may stay silent before its port is looked at, as Chrome waits.
    static let patience: TimeInterval = 3
}

extension Tab {
    /// "Continue to Site" on the insecure page: the site excused for this
    /// session, and the page over http.
    func continuePastInsecure() {
        guard let insecure else { return }
        HTTPSFirst.admit(insecure.host)
        go(to: insecure.url)
    }

    /// "Go Back" on the insecure page, which never loaded.
    func backFromInsecure() {
        guard let left = insecure else { return }
        guard let page = builtPage as? ChromiumPage else {
            insecure = nil
            return leaveUnshown()
        }
        // Chrome holds a refused certificate three seconds for its own warning.
        page.stopLoading()
        // Chromium may have put an error page of its own in the tab's history,
        // or stopped before it did: only the history says which.
        Task { @MainActor [weak self] in
            let history = try? await page.navigationHistory()
            guard let self, insecure == left, builtPage === page else { return }
            insecure = nil
            failure = nil
            let here = history.flatMap { $0.entries.indices.contains($0.currentIndex) ? $0.entries[$0.currentIndex].url : nil }
            let failed = [left.url, HTTPSFirst.https(left.url)].compactMap { $0.flatMap(WWWRetry.key) }
            if let here, here.absoluteString != "about:blank", !failed.contains(WWWRetry.key(here) ?? "") {
                _ = settleOnShown()
                setAddressOptimistically(here)
            } else if page.canGoBack {
                back()
            } else if onBackAtStart?(self) != true {
                onCloseUnshown?(self)
            }
        }
    }
}

extension ChromiumPage {
    /// The http address behind an https one Chromium went to by itself. It
    /// upgrades a public site's http before Browser is asked, and with no
    /// https there it neither goes back to http nor says it was asked for.
    func askedInTheClear(_ url: URL?) -> URL? {
        guard let clearAddress, let https = HTTPSFirst.https(clearAddress), let url, WWWRetry.key(https) == WWWRetry.key(url) else { return nil }
        return clearAddress
    }

    /// Every hop of the tab's own page, as Chromium first asks for it.
    func hop(_ url: URL) {
        if url.scheme?.lowercased() == "http" { clearAddress = url } else if askedInTheClear(url) == nil { clearAddress = nil }
    }

    /// Where a request goes instead: to https, or for a site gone on with,
    /// back to the http Chromium itself left.
    func secured(_ request: URLRequest) -> URL? {
        if let https = HTTPSFirst.secure(request) { return https }
        guard let http = askedInTheClear(request.url), HTTPSFirst.admits(http) else { return nil }
        return http
    }
}

extension Browser {
    /// A page on its way to http that goes to https instead: noted, for its
    /// failure to be told from any other's. False when the site sent the tab
    /// straight back to http, which is stopped here.
    func upgrading(_ tab: Tab, _ action: PageAction) -> Bool {
        // Every load starts over but a redirect, a hop of the one before, and
        // the https address an upgrade went to, asked about in turn.
        let upgraded = action.request.url?.scheme?.lowercased() == "https"
            && action.request.url.flatMap(WWWRetry.key).map({ tab.upgrades[$0] != nil }) == true
        if !action.redirect, !upgraded { tab.upgrades = [:] }
        // WebKit takes a step through the history as it was.
        if action.kind == .backForward, tab.builtPage?.engine == .webKit { return true }
        var request = action.request
        if let http = (tab.builtPage as? ChromiumPage)?.askedInTheClear(request.url),
           request.url.flatMap(WWWRetry.key).map({ tab.upgrades[$0] == nil }) == true { request.url = http }
        guard let url = request.url, let https = HTTPSFirst.secure(request),
              let key = WWWRetry.key(https) else { return true }
        guard tab.upgrades[key] == nil else {
            stopInsecure(tab, at: url)
            return false
        }
        watch(tab, key, asked: url, over: https)
        return true
    }

    /// Notes an upgrade, for its failure to be told from any other's, and
    /// looks at a port that stays silent.
    func watch(_ tab: Tab, _ key: String, asked url: URL, over https: URL) {
        tab.upgrades[key] = url
        // A port that drops what it is sent never fails, it only waits. Not
        // looked at through an extension's proxy, which this look goes around.
        guard ExtensionProxy.applied.isEmpty else { return }
        Task { @MainActor [weak self, weak tab] in
            try? await Task.sleep(for: .seconds(HTTPSFirst.patience))
            guard tab?.upgrades[key] == url, !(await LocalHTTPS.answers(https)),
                  let self, let tab, tab.upgrades[key] == url else { return }
            if tab.builtPage?.engine == .webKit { tab.builtPage?.stopLoading() }
            self.stopInsecure(tab, at: url)
        }
    }

    /// A load that failed over https though http was asked for, or though
    /// https was only Yab's guess for a name typed bare.
    func stopInsecure(_ tab: Tab, failed: URL, domain: String, code: Int) -> Bool {
        // What follows the certificate or the failure already told of.
        if let insecure = tab.insecure, insecure.host == failed.host() { return true }
        guard HTTPSFirst.on, HTTPSFirst.refused(domain: domain, code: code), let key = WWWRetry.key(failed) else { return false }
        // WebKit's own upgrade names the http address it was asked for.
        if let http = tab.upgrades[key] ?? tab.upgrades.values.first(where: { WWWRetry.key($0) == key }) {
            stopInsecure(tab, at: http)
            return true
        }
        // A certificate refused is https answering: the typed name keeps the
        // Untrusted page and its way through.
        let certificate = domain == "net" ? (-299 ... -200).contains(code)
            : (NSURLErrorServerCertificateNotYetValid ... NSURLErrorServerCertificateHasBadDate).contains(code)
        guard !certificate, let http = tab.httpNavigation.claim(failed, code: NSURLErrorCannotConnectToHost) else { return false }
        if HTTPSFirst.secure(URLRequest(url: http)) != nil { stopInsecure(tab, at: http) } else { tab.go(to: http) }
        return true
    }

    /// The https an http address went to showed a certificate this Mac
    /// refused. Chromium names only its host and port.
    func stopInsecure(_ tab: Tab, refused certificate: PageCertificate) -> Bool {
        guard let http = tab.upgrades.values.first(where: { http in
            http.host().map(CertificateException.hostName) == certificate.host
                && (http.port.flatMap { $0 == 80 ? nil : $0 } ?? 443) == certificate.port
        }) else { return false }
        stopInsecure(tab, at: http)
        return true
    }

    private func stopInsecure(_ tab: Tab, at http: URL) {
        // Chromium goes on by itself behind the warning: back to http, or
        // loading its failed page again. WebKit has ended the load, and
        // stopped now it would keep the failed address as the page's own.
        if tab.builtPage?.engine == .chromium { tab.builtPage?.stopLoading() }
        tab.untrusted = nil
        tab.upgrades = [:]
        tab.setAddressOptimistically(http)
        tab.insecure = InsecureSite(host: http.host() ?? "", url: http)
    }
}
