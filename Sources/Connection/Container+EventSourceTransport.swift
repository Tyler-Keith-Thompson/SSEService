// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import DependencyInjection

extension Container {
    // Named for its library rather than `Container.httpTransport`: an app, or another library it
    // imports, may declare a `Container.httpTransport` of its own, and two such members from
    // different modules make every use of the name ambiguous where both are imported.
    // `.cached`: the transport owns a client and its connection pool, so one per container lets
    // requests share connections. The client shuts down when the container releases the transport
    // and the last body it returned is done with.
    /// The transport every event stream sends its requests through.
    ///
    /// Resolves to the production transport on AsyncHTTPClient: it follows redirects (up to 20),
    /// fails a connection at once instead of retrying it, gives up connecting after 10 seconds, and
    /// never times out a body that goes quiet. Register a different transport to change any of
    /// that, or a `MockHTTPTransport` in tests.
    public static let eventSourceTransport = Factory(scope: .cached) { _HTTPTransport() as HTTPTransport }
}

#endif
