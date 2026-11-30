// What a request's log metadata holds: its method, scheme, host, port and path, and nothing that
// may carry a credential (the query, the fragment, user information, header fields). Each test is
// self-contained.

// Not on WASI, which doesn't build Connection.
#if !os(WASI)

import Connection
import HTTPTypes
import Logging
import PropertyBased
import SSEServiceTestSupport
import Testing

@Suite("HTTPRequest's log metadata")
struct HTTPRequestLogMetadataTests {
    @Test("The metadata holds the method, scheme, host, port and path")
    func holdsMethodSchemeHostPortAndPath() {
        let sut = HTTPRequest(method: .post, scheme: "https", authority: "example.com:8443", path: "/v1/stream")
        let expected: Logger.Metadata = [
            "http.request.method": "POST",
            "url.scheme": "https",
            "server.address": "example.com",
            "server.port": "8443",
            "url.path": "/v1/stream",
        ]

        let actual = sut.logMetadata

        #expect(actual == expected)
    }

    @Test("An absolute-form path, a whole URL with its user information, is left out")
    func leavesOutAbsoluteFormPath() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "https://user:secret@example.com/v1/stream")
        let expected: Logger.Metadata = [
            "http.request.method": "GET",
            "url.scheme": "https",
            "server.address": "example.com",
        ]

        let actual = sut.logMetadata

        #expect(actual == expected)
    }

    @Test("The query and the fragment are left out of the path")
    func leavesOutQueryAndFragment() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/stream?token=secret#part")
        let expected: Logger.MetadataValue = "/stream"

        let actual = sut.logMetadata["url.path"]

        #expect(actual == expected)
    }

    @Test("A fragment with no query is left out of the path")
    func leavesOutFragment() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/stream#secret")
        let expected: Logger.MetadataValue = "/stream"

        let actual = sut.logMetadata["url.path"]

        #expect(actual == expected)
    }

    @Test("A path that is only a query logs as empty")
    func pathOfOnlyQueryIsEmpty() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "?token=secret")
        let expected: Logger.MetadataValue = ""

        let actual = sut.logMetadata["url.path"]

        #expect(actual == expected)
    }

    @Test("User information in the authority is left out")
    func leavesOutUserInformation() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "user:p@ss@example.com:8080", path: "/")
        let expectedAddress: Logger.MetadataValue = "example.com"
        let expectedPort: Logger.MetadataValue = "8080"

        let actual = sut.logMetadata

        #expect(actual["server.address"] == expectedAddress)
        #expect(actual["server.port"] == expectedPort)
    }

    @Test("An authority with no port logs no port")
    func authorityWithoutPort() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/")
        let expectedAddress: Logger.MetadataValue = "example.com"

        let actual = sut.logMetadata

        #expect(actual["server.address"] == expectedAddress)
        #expect(actual["server.port"] == nil)
    }

    @Test("An authority ending in a colon logs no port")
    func authorityWithEmptyPort() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com:", path: "/")
        let expectedAddress: Logger.MetadataValue = "example.com"

        let actual = sut.logMetadata

        #expect(actual["server.address"] == expectedAddress)
        #expect(actual["server.port"] == nil)
    }

    @Test("A bracketed IPv6 host keeps its colons, and its port is split off")
    func ipv6HostAndPort() {
        let sut = HTTPRequest(method: .get, scheme: "http", authority: "[::1]:8080", path: "/")
        let expectedAddress: Logger.MetadataValue = "[::1]"
        let expectedPort: Logger.MetadataValue = "8080"

        let actual = sut.logMetadata

        #expect(actual["server.address"] == expectedAddress)
        #expect(actual["server.port"] == expectedPort)
    }

    @Test("A bracketed IPv6 host with no port logs no port")
    func ipv6HostWithoutPort() {
        let sut = HTTPRequest(method: .get, scheme: "http", authority: "[::1]", path: "/")
        let expectedAddress: Logger.MetadataValue = "[::1]"

        let actual = sut.logMetadata

        #expect(actual["server.address"] == expectedAddress)
        #expect(actual["server.port"] == nil)
    }

    @Test("Header fields are never in the metadata")
    func leavesOutHeaderFields() {
        let secret = "Bearer secret"
        var sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/")
        sut.headerFields[.authorization] = secret
        sut.headerFields[.cookie] = secret
        let expected: Set<String> = ["http.request.method", "url.scheme", "server.address", "url.path"]

        let actual = sut.logMetadata

        #expect(Set(actual.keys) == expected)
        #expect(!actual.values.contains { "\($0)".contains(secret) })
    }

    @Test("A request with no scheme, authority or path logs only its method")
    func onlyMethod() {
        let sut = HTTPRequest(method: .connect, scheme: nil, authority: nil, path: nil)
        let expected: Logger.Metadata = ["http.request.method": "CONNECT"]

        let actual = sut.logMetadata

        #expect(actual == expected)
    }

    @Test("The metadata is the URL's parts, without its user information, query or fragment", .tags(.randomized))
    func matchesPartsOfURL() async {
        let word = Gen.letterOrNumber.string(of: 1 ... 8)
        let port = Gen.int(in: 1 ... 65535).optional
        let segments = word.array(of: 0 ... 4)
        let secret = Gen.letterOrNumber.string(of: 0 ... 8).optional
        await propertyCheck(count: 300, input: word, port, segments, secret) { host, port, segments, secret in
            let path = "/" + segments.joined(separator: "/")
            let authority = (secret.map { "user:\($0)@" } ?? "") + host + (port.map { ":\($0)" } ?? "")
            let query = secret.map { "?token=\($0)#\($0)" } ?? ""
            let sut = HTTPRequest(method: .get, scheme: "https", authority: authority, path: path + query)
            var expected: Logger.Metadata = [
                "http.request.method": "GET",
                "url.scheme": "https",
                "server.address": "\(host)",
                "url.path": "\(path)",
            ]
            expected["server.port"] = port.map { "\($0)" }

            let actual = sut.logMetadata

            #expect(actual == expected)
        }
    }
}

#endif
