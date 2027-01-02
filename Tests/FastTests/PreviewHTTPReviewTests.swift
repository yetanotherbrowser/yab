import Foundation
import Testing
@testable import Fast

struct PreviewHTTPReviewTests {
    @Test func onlyPublicAddressesAreAllowed() {
        for address in ["127.0.0.1", "10.2.3.4", "172.16.0.1", "192.168.1.2", "169.254.169.254",
                        "100.64.0.1", "0.0.0.0", "224.0.0.1", "::1", "fe80::1", "fc00::1",
                        "::ffff:127.0.0.1", "2002:7f00:1::", "2001:db8::1"] {
            #expect(!PreviewHTTP.publicAddress(address))
        }
        for address in ["8.8.8.8", "1.1.1.1", "2606:4700:4700::1111"] {
            #expect(PreviewHTTP.publicAddress(address))
        }
    }

    @Test func boundedResponseHandlesChunksAndRedirects() {
        let chunked = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n4\r\ntest\r\n3\r\ning\r\n0\r\n\r\n".utf8)
        #expect(PreviewHTTP.parse(chunked, limit: 20, prefix: false)?.body == Data("testing".utf8))
        #expect(PreviewHTTP.parse(chunked, limit: 4, prefix: true)?.body == Data("test".utf8))
        #expect(PreviewHTTP.parse(chunked, limit: 4, prefix: false) == nil)
        let redirect = Data("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1/\r\n\r\n".utf8)
        #expect(PreviewHTTP.parse(redirect, limit: 20, prefix: false)?.headers["location"] == "http://127.0.0.1/")
        let malformed = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n\r\n".utf8)
        #expect(PreviewHTTP.parse(malformed, limit: 20, prefix: false) == nil)
    }

    @Test func localPreviewIsBlockedBeforeConnecting() async {
        #expect(await PreviewHTTP.read(URL(string: "http://127.0.0.1/")!, limit: 100, prefix: true) == nil)
        #expect(await PreviewHTTP.read(URL(string: "http://192.168.1.1/")!, limit: 100, prefix: true) == nil)
    }
}
