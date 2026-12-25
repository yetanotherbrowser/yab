import Foundation
import Network
import Security
import Darwin

/// A bounded HTTP client for note previews. Resolve first, then connect to
/// the validated numeric address. TLS still authenticates the original host.
enum PreviewHTTP {
    static func publicAddress(_ address: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, address, &v4) == 1 {
            let bytes = withUnsafeBytes(of: &v4) { Array($0) }
            let a = Int(bytes[0]), b = Int(bytes[1]), c = Int(bytes[2])
            return a > 0 && a < 224 && a != 10 && a != 127 &&
                !(a == 100 && (64...127).contains(b)) &&
                !(a == 169 && b == 254) && !(a == 172 && (16...31).contains(b)) &&
                !(a == 192 && b == 168) && !(a == 192 && b == 0 && (c == 0 || c == 2)) &&
                !(a == 192 && b == 88 && c == 99) &&
                !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
                !(a == 203 && b == 0 && c == 113)
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, address, &v6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &v6) { Array($0) }
        // Only global unicast. Exclude special use, documentation and 6to4.
        return bytes[0] & 0xe0 == 0x20 &&
            !(bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] < 0x02) &&
            !(bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0x0d && bytes[3] == 0xb8) &&
            !(bytes[0] == 0x20 && bytes[1] == 0x02) &&
            !(bytes[0] == 0x3f && bytes[1] == 0xff && bytes[2] < 0x10)
    }

    private static func resolve(_ host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let result else { return [] }
        defer { freeaddrinfo(result) }
        var cursor: UnsafeMutablePointer<addrinfo>? = result
        var addresses: [String] = []
        while let item = cursor {
            let info = item.pointee
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.ai_addr, info.ai_addrlen, &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                let address = String(cString: buffer)
                if !addresses.contains(address) { addresses.append(address) }
            }
            cursor = info.ai_next
        }
        return addresses
    }

    static func read(_ input: URL, limit: Int, prefix: Bool) async -> (Data, URL)? {
        var url = input
        for _ in 0..<6 {
            guard NoteLinkPreview.publicURL(url), let host = url.host,
                  url.user == nil, url.password == nil,
                  let scheme = url.scheme?.lowercased(),
                  url.port == nil || url.port == (scheme == "https" ? 443 : 80),
                  host.utf8.allSatisfy({ $0 > 32 && $0 < 127 }) else { return nil }
            let addresses = await Task.detached { resolve(host) }.value
            // Reject mixed answers too. Never resolve again at connect time.
            guard !addresses.isEmpty, addresses.allSatisfy(publicAddress) else { return nil }
            guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
            let path = (parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath) +
                (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
            let request = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nAccept-Encoding: identity\r\nUser-Agent: Yab/1.0\r\n\r\n"
            var response: Data?
            for address in addresses.prefix(3) {
                let connection = PreviewConnection(address: address, host: host, secure: scheme == "https",
                                                   request: Data(request.utf8), maxBytes: limit * 2 + 65_536)
                if let data = await connection.read() { response = data; break }
            }
            guard let response, let parsed = parse(response, limit: limit, prefix: prefix) else { return nil }
            if [301, 302, 303, 307, 308].contains(parsed.status) {
                guard let location = parsed.headers["location"],
                      let next = URL(string: location, relativeTo: url)?.absoluteURL else { return nil }
                url = next
                continue
            }
            guard (200..<300).contains(parsed.status) else { return nil }
            return (parsed.body, url)
        }
        return nil
    }

    struct Response {
        var status: Int
        var headers: [String: String]
        var body: Data
    }

    static func parse(_ data: Data, limit: Int, prefix: Bool) -> Response? {
        guard let boundary = data.range(of: Data([13, 10, 13, 10])), boundary.lowerBound <= 65_536,
              let head = String(data: data[..<boundary.lowerBound], encoding: .isoLatin1) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let statusLine = lines[0].split(separator: " ")
        guard statusLine.count >= 2, statusLine[0].hasPrefix("HTTP/1."), let status = Int(statusLine[1]) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[String(line[..<colon]).lowercased()] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        guard headers["content-encoding"] == nil || headers["content-encoding"]?.lowercased() == "identity" else { return nil }
        if (300..<400).contains(status) { return Response(status: status, headers: headers, body: Data()) }
        var body = Data(data[boundary.upperBound...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            var decoded = Data()
            let crlf = Data([13, 10])
            while !body.isEmpty {
                guard let line = body.range(of: crlf),
                      let sizeText = String(data: body[..<line.lowerBound], encoding: .ascii),
                      let digits = sizeText.split(separator: ";", omittingEmptySubsequences: false).first,
                      let size = Int(digits, radix: 16), size >= 0 else { return nil }
                body.removeSubrange(..<line.upperBound)
                if size == 0 { break }
                let take = min(size, body.count, limit + 1 - decoded.count)
                decoded.append(body.prefix(take))
                if decoded.count > limit || take < size {
                    return prefix && decoded.count >= limit ? Response(status: status, headers: headers, body: Data(decoded.prefix(limit))) : nil
                }
                body.removeFirst(take)
                guard body.starts(with: crlf) else { return nil }
                body.removeFirst(2)
            }
            body = decoded
        } else if let length = headers["content-length"].flatMap(Int.init), length >= 0 {
            if body.count < min(length, limit + 1) && !(prefix && body.count >= limit) { return nil }
            body = Data(body.prefix(length))
        }
        if body.count > limit && !prefix { return nil }
        return Response(status: status, headers: headers, body: Data(body.prefix(limit)))
    }
}

private final class PreviewConnection: @unchecked Sendable {
    private let queue = DispatchQueue(label: "yab.preview.connection")
    private let connection: NWConnection
    private let request: Data
    private let maxBytes: Int
    private var data = Data()
    private var completion: CheckedContinuation<Data?, Never>?

    init(address: String, host: String, secure: Bool, request: Data, maxBytes: Int) {
        let parameters: NWParameters
        if secure {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, host)
            parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else { parameters = .tcp }
        connection = NWConnection(host: NWEndpoint.Host(address), port: secure ? 443 : 80, using: parameters)
        self.request = request
        self.maxBytes = maxBytes
    }

    func read() async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                self.completion = continuation
                self.connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        self.connection.send(content: self.request, completion: .contentProcessed { error in
                            if error != nil { self.finish(nil) } else { self.receive() }
                        })
                    case .failed, .cancelled: self.finish(nil)
                    default: break
                    }
                }
                self.connection.start(queue: self.queue)
                self.queue.asyncAfter(deadline: .now() + 12) { self.finish(nil) }
            }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { bytes, _, complete, error in
            if let bytes { self.data.append(bytes) }
            if error != nil { self.finish(nil) }
            else if complete || self.data.count >= self.maxBytes { self.finish(self.data) }
            else if let boundary = self.data.range(of: Data([13, 10, 13, 10])),
                    let head = String(data: self.data[..<boundary.lowerBound], encoding: .ascii),
                    let status = head.split(separator: " ").dropFirst().first.flatMap({ Int($0) }),
                    (300..<400).contains(status) { self.finish(self.data) }
            else { self.receive() }
        }
    }

    private func finish(_ value: Data?) {
        guard let completion else { return }
        self.completion = nil
        connection.cancel()
        completion.resume(returning: value)
    }
}
