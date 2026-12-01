// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import HTTPTypes
import Logging

extension HTTPRequest {
    // `package` so the event source logs its requests the same way and builds its errors from the
    // same parts, so its logs and errors can't drift apart, and so the tests can pin what is left
    // out.

    /// The request's method, scheme, host, port and origin-form path alone.
    ///
    /// The authority's user information, the query, the fragment and every header field are left
    /// out, as any of them may hold a credential. An absolute-form path is a whole URL, user
    /// information included, so it's left out too, leaving the path `nil`.
    ///
    /// - Complexity: O(*n*), where *n* is the length of the authority and the path.
    package var withoutCredentials: HTTPRequest {
        // RFC 3986's authority is `[userinfo@]host[:port]`, and only userinfo may hold an `@`.
        let hostAndPort = authority.map { authority in
            authority.lastIndex(of: "@").map { String(authority[authority.index(after: $0)...]) } ?? authority
        }
        // Only an origin-form path (`/…`, or empty before a query).
        let originFormPath = path
            .map { String($0.prefix { $0 != "?" && $0 != "#" }) }
            .flatMap { $0.isEmpty || $0.hasPrefix("/") ? $0 : nil }
        return HTTPRequest(method: method, scheme: scheme, authority: hostAndPort, path: originFormPath)
    }

    // The keys are OpenTelemetry's semantic-convention attribute names.
    /// The request as log metadata: its method, scheme, host, port and path, and nothing else.
    ///
    /// The parts are `withoutCredentials`'s, so the query, any user information in the
    /// authority, and every header field are left out, as any of them may hold a credential.
    ///
    /// - Complexity: O(*n*), where *n* is the length of the authority and the path.
    package var logMetadata: Logger.Metadata {
        let request = withoutCredentials
        var metadata: Logger.Metadata = ["http.request.method": "\(request.method.rawValue)"]
        if let scheme = request.scheme {
            metadata["url.scheme"] = "\(scheme)"
        }
        if let authority = request.authority {
            let server = Server(hostAndPort: authority)
            metadata["server.address"] = "\(server.address)"
            if let port = server.port {
                metadata["server.port"] = "\(port)"
            }
        }
        if let path = request.path {
            metadata["url.path"] = "\(path)"
        }
        return metadata
    }
}

/// The host and port of an authority that holds no user information.
private struct Server {
    let address: Substring
    let port: Substring?

    init(hostAndPort: String) {
        // An IPv6 literal is bracketed, and holds colons of its own.
        let hostEnd = hostAndPort.hasPrefix("[") ? hostAndPort.firstIndex(of: "]").map(hostAndPort.index(after:)) : hostAndPort.firstIndex(of: ":")
        guard let hostEnd, hostEnd < hostAndPort.endIndex, hostAndPort[hostEnd] == ":" else {
            address = hostAndPort[...]
            port = nil
            return
        }
        address = hostAndPort[..<hostEnd]
        let port = hostAndPort[hostAndPort.index(after: hostEnd)...]
        self.port = port.isEmpty ? nil : port
    }
}

#endif
