// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import HTTPTypes
import Logging

extension HTTPRequest {
    // `package` so the event source logs its requests the same way, and the tests can pin what is
    // left out. The keys are OpenTelemetry's semantic-convention attribute names.

    /// The request as log metadata: its method, scheme, host, port and path, and nothing else.
    ///
    /// The query, any user information in the authority, and every header field are left out, as
    /// any of them may hold a credential.
    ///
    /// - Complexity: O(*n*), where *n* is the length of the authority and the path.
    package var logMetadata: Logger.Metadata {
        var metadata: Logger.Metadata = ["http.request.method": "\(method.rawValue)"]
        if let scheme {
            metadata["url.scheme"] = "\(scheme)"
        }
        if let authority {
            let server = Server(authority: authority)
            metadata["server.address"] = "\(server.address)"
            if let port = server.port {
                metadata["server.port"] = "\(port)"
            }
        }
        // Only an origin-form path (`/…`, or empty before a query): an absolute-form one is a
        // whole URL, user information included.
        if let path {
            let pathOnly = path.prefix { $0 != "?" && $0 != "#" }
            if pathOnly.isEmpty || pathOnly.hasPrefix("/") {
                metadata["url.path"] = "\(pathOnly)"
            }
        }
        return metadata
    }
}

/// The host and port of a request's authority, without its user information.
private struct Server {
    let address: Substring
    let port: Substring?

    init(authority: String) {
        // RFC 3986's authority is `[userinfo@]host[:port]`, and only userinfo may hold an `@`.
        let hostAndPort = authority.lastIndex(of: "@").map { authority[authority.index(after: $0)...] } ?? authority[...]
        // An IPv6 literal is bracketed, and holds colons of its own.
        let hostEnd = hostAndPort.hasPrefix("[") ? hostAndPort.firstIndex(of: "]").map(hostAndPort.index(after:)) : hostAndPort.firstIndex(of: ":")
        guard let hostEnd, hostEnd < hostAndPort.endIndex, hostAndPort[hostEnd] == ":" else {
            address = hostAndPort
            port = nil
            return
        }
        address = hostAndPort[..<hostEnd]
        let port = hostAndPort[hostAndPort.index(after: hostEnd)...]
        self.port = port.isEmpty ? nil : port
    }
}

#endif
