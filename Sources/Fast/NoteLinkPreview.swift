import Foundation

/// Metadata is fetched outside the editor's network-isolated web view.
enum NoteLinkPreview {
    struct Card {
        var title: String
        var description: String = ""
        var site: String = ""
        var image: String = ""
        var video: String = ""

        var message: [String: String] {
            ["title": title, "description": description, "site": site, "image": image, "video": video]
        }
    }

    static func publicURL(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), host.contains("."),
              !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              !host.contains(":"), !host.hasPrefix("127."), !host.hasPrefix("10."),
              !host.hasPrefix("192.168."), !host.hasPrefix("169.254."),
              !host.hasPrefix("0.") else { return false }
        let parts = host.split(separator: ".")
        if parts.count == 4, parts.allSatisfy({ Int($0) != nil }),
           let first = Int(parts[0]), let second = Int(parts[1]) {
            return first < 224 && first != 127 && first != 10 && first != 0 &&
                !(first == 172 && (16...31).contains(second)) &&
                !(first == 192 && second == 168) && !(first == 169 && second == 254)
        }
        return true
    }

    static func videoID(_ url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        let id: String?
        if host == "youtu.be" {
            id = url.pathComponents.dropFirst().first
        } else if ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host) {
            let path = url.pathComponents
            if path.count > 2, ["shorts", "embed", "live"].contains(path[1]) { id = path[2] }
            else { id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value }
        } else { return nil }
        guard let id, id.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    private static func read(_ url: URL, limit: Int, prefix: Bool = false) async -> (Data, URL)? {
        guard publicURL(url) else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: Redirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let final = response.url, publicURL(final),
                  prefix || response.expectedContentLength <= Int64(limit) else { return nil }
            var data = Data()
            for try await byte in bytes {
                if data.count == limit { return prefix ? (data, final) : nil }
                data.append(byte)
            }
            return (data, final)
        } catch { return nil }
    }

    static func fetch(_ url: URL) async -> [String: String] {
        guard publicURL(url) else { return [:] }
        var card = Card(title: url.host ?? url.absoluteString, site: url.host ?? "")
        if let id = videoID(url) {
            card.video = id
            card.site = "YouTube"
            card.image = "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
            var components = URLComponents(string: "https://www.youtube.com/oembed")!
            components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString), URLQueryItem(name: "format", value: "json")]
            if let endpoint = components.url, let (data, _) = await read(endpoint, limit: 128_000),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let title = json["title"] as? String {
                card.title = title
                card.description = json["author_name"] as? String ?? ""
            }
        } else if let (data, final) = await read(url, limit: 512_000, prefix: true),
                  let html = String(data: data, encoding: .utf8) {
            let values = metadata(html)
            card.title = values["og:title"] ?? values["twitter:title"] ?? pageTitle(html) ?? card.title
            card.description = values["og:description"] ?? values["description"] ?? values["twitter:description"] ?? ""
            card.site = values["og:site_name"] ?? card.site
            if let image = values["og:image"] ?? values["twitter:image"],
               let resolved = URL(string: image, relativeTo: final)?.absoluteURL, publicURL(resolved) {
                card.image = resolved.absoluteString
            }
        }
        var result = card.message
        if let image = URL(string: card.image), let (data, _) = await read(image, limit: 1_000_000),
           let kind = imageType(data) {
            result["thumbnail"] = "data:\(kind);base64," + data.base64EncodedString()
        }
        return result
    }

    private static func imageType(_ data: Data) -> String? {
        if data.starts(with: [0xff, 0xd8, 0xff]) { return "image/jpeg" }
        if data.starts(with: [0x89, 0x50, 0x4e, 0x47]) { return "image/png" }
        if data.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if data.count > 12, String(data: data.prefix(4), encoding: .ascii) == "RIFF",
           String(data: data[8..<12], encoding: .ascii) == "WEBP" { return "image/webp" }
        return nil
    }

    private static func metadata(_ html: String) -> [String: String] {
        let tags = captures(#"(?is)<meta\b[^>]*>"#, in: html).map { $0[0] }
        var result: [String: String] = [:]
        for tag in tags {
            var attributes: [String: String] = [:]
            for match in captures(#"(?is)([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#, in: tag) {
                attributes[match[1].lowercased()] = decode(match.dropFirst(2).first(where: { !$0.isEmpty }) ?? "")
            }
            if let key = attributes["property"] ?? attributes["name"], let value = attributes["content"] {
                result[key.lowercased()] = String(value.prefix(500))
            }
        }
        return result
    }

    private static func pageTitle(_ html: String) -> String? {
        captures(#"(?is)<title\b[^>]*>(.*?)</title>"#, in: html).first.map { String(decode($0[1]).prefix(200)) }
    }

    private static func captures(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : ns.substring(with: match.range(at: $0)) }
        }
    }

    private static func decode(_ text: String) -> String {
        var value = text
        for (entity, replacement) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&amp;", "&")] {
            value = value.replacingOccurrences(of: entity, with: replacement)
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url.map(NoteLinkPreview.publicURL) == true ? request : nil)
        }
    }
}
