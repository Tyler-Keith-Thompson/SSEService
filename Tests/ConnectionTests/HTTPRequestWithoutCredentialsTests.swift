// What a request keeps without its credentials: its method, scheme, host, port and origin-form
// path, and nothing that may carry a credential (the query, the fragment, user information, header
// fields, an absolute-form path). Each test is self-contained.

// Not on WASI, which doesn't build Connection.
#if !os(WASI)

import Connection
import HTTPTypes
import PropertyBased
import SSEServiceTestSupport
import Testing

@Suite("HTTPRequest without credentials")
struct HTTPRequestWithoutCredentialsTests {
    @Test("The method, scheme, host, port and path are kept")
    func keepsMethodSchemeHostPortAndPath() {
        let sut = HTTPRequest(method: .post, scheme: "https", authority: "example.com:8443", path: "/v1/stream")
        let expected = HTTPRequest(method: .post, scheme: "https", authority: "example.com:8443", path: "/v1/stream")

        let actual = sut.withoutCredentials

        #expect(actual == expected)
    }

    @Test("User information in the authority is left out, up to its last @")
    func leavesOutUserInformation() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "user:p@ss@example.com:8080", path: "/")
        let expected: String? = "example.com:8080"

        let actual = sut.withoutCredentials.authority

        #expect(actual == expected)
    }

    @Test("The query and the fragment are left out of the path")
    func leavesOutQueryAndFragment() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/stream?token=secret#part")
        let expected: String? = "/stream"

        let actual = sut.withoutCredentials.path

        #expect(actual == expected)
    }

    @Test("A path that is only a query becomes empty")
    func pathOfOnlyQueryIsEmpty() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "?token=secret")
        let expected: String? = ""

        let actual = sut.withoutCredentials.path

        #expect(actual == expected)
    }

    @Test("An absolute-form path, a whole URL with its user information, is left out")
    func leavesOutAbsoluteFormPath() {
        let sut = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "https://user:secret@example.com/v1/stream")
        let expected = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: nil)

        let actual = sut.withoutCredentials

        #expect(actual == expected)
    }

    @Test("Header fields are left out")
    func leavesOutHeaderFields() {
        let sut = HTTPRequest(
            method: .get,
            scheme: "https",
            authority: "example.com",
            path: "/",
            headerFields: [.authorization: "Bearer secret", .cookie: "session=secret"]
        )
        let expected: HTTPFields = [:]

        let actual = sut.withoutCredentials.headerFields

        #expect(actual == expected)
    }

    @Test("A request with no scheme, authority or path keeps only its method")
    func onlyMethod() {
        let sut = HTTPRequest(method: .connect, scheme: nil, authority: nil, path: nil)
        let expected = HTTPRequest(method: .connect, scheme: nil, authority: nil, path: nil)

        let actual = sut.withoutCredentials

        #expect(actual == expected)
    }

    @Test("The request keeps the URL's parts, without its user information, query or fragment", .tags(.randomized))
    func matchesPartsOfURL() async {
        let word = Gen.letterOrNumber.string(of: 1 ... 8)
        let port = Gen.int(in: 1 ... 65535).optional
        let segments = word.array(of: 0 ... 4)
        let secret = Gen.letterOrNumber.string(of: 0 ... 8).optional
        await propertyCheck(count: 300, input: word, port, segments, secret) { host, port, segments, secret in
            let path = "/" + segments.joined(separator: "/")
            let hostAndPort = host + (port.map { ":\($0)" } ?? "")
            let authority = (secret.map { "user:\($0)@" } ?? "") + hostAndPort
            let query = secret.map { "?token=\($0)#\($0)" } ?? ""
            let sut = HTTPRequest(method: .get, scheme: "https", authority: authority, path: path + query, headerFields: [.authorization: "secret"])
            let expected = HTTPRequest(method: .get, scheme: "https", authority: hostAndPort, path: path)

            let actual = sut.withoutCredentials

            #expect(actual == expected)
        }
    }
}

#endif
