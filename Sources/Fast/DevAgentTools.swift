import Foundation

extension Tab {
    func devtoolsRead(_ kind: String, limit: Int = 100) -> [String: Any] {
        func safe(_ text: String) -> String {
            DevCopy.clean(text).replacingOccurrences(of: "(?i)(bearer\\s+)[A-Za-z0-9._~+/-]+", with: "$1[redacted]", options: .regularExpression)
                .replacingOccurrences(of: "(?i)((?:access_token|refresh_token|api_key|authorization|password|secret|session_token)[=:]\\s*)[^\\s&,;]+", with: "$1[redacted]", options: .regularExpression)
        }
        func url(_ text: String) -> String {
            guard var u = URLComponents(string: text) else { return "" }
            u.user = nil; u.password = nil; u.fragment = nil
            let hidden = ["token", "key", "auth", "secret", "password", "session", "signature", "code"]
            u.queryItems = u.queryItems?.map { item in hidden.contains(where: { item.name.lowercased().contains($0) }) ? URLQueryItem(name: item.name, value: "[redacted]") : item }
            return u.string ?? ""
        }
        // Nothing of a site hidden from AI: a frame of it on the page, or
        // what the page asked of it.
        let all = AIUse.hiddenSites.isEmpty
        func told(_ text: String) -> Bool { all || !AIUse.hidesSite(of: URL(string: text)) }
        // Chrome's own DevTools hold their records in their frontend; what
        // Yab has of a Chromium tab is the page's log (DevRelay), heard from
        // when the card came out.
        if builtPage is ChromiumPage {
            if !devListening { listenDev(true) }
            switch kind {
            case "devtools_console":
                return ["messages": devLog.entries.filter { told($0.source) }.suffix(limit).map { ["level": $0.level.rawValue, "text": safe($0.text), "url": url($0.source), "count": $0.count] as [String: Any] }]
            case "devtools_network":
                return ["requests": devLog.requests.filter { told($0.url) }.suffix(limit).map { ["url": url($0.url), "status": $0.status, "method": $0.method, "type": $0.kind] as [String: Any] }]
            default:
                return ["error": "On a Chromium tab this is in Chrome's DevTools, in the card; only the console and network are read here."]
            }
        }
        let model = devModel(DevWorkbench.self)
        switch kind {
        case "devtools_comments":
            return ["comments": model.comments.filter { told($0.url) }.map { ["url": url($0.url), "selector": safe($0.selector), "text": safe($0.text), "html": safe($0.html)] }]
        case "devtools_console":
            return ["messages": devModel(ConsoleLog.self).messages.filter { told($0.url) }.suffix(limit).map { ["level": $0.level, "text": safe($0.words), "url": url($0.url), "line": $0.line, "count": $0.count] as [String: Any] }]
        case "devtools_network":
            return ["requests": netLog.rows.filter { told($0.url) }.suffix(limit).map { ["url": url($0.url), "status": $0.status, "method": $0.method, "type": $0.resource.type] as [String: Any] }]
        case "devtools_trace":
            return ["recording": model.recording, "events": model.trace.suffix(limit).map { ["name": $0.name, "durationMs": $0.duration, "depth": $0.depth] as [String: Any] }]
        case "devtools_styles":
            return ["selectedNode": model.selectedNode, "styles": model.styles.map { ["selector": safe($0.selector), "declarations": safe($0.text)] }, "computed": model.computed.map { ["name": $0.name, "value": safe($0.value)] }]
        default: return ["error": "Unknown Developer Tools reader"]
        }
    }
}
