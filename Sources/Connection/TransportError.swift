// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

/// Why an ``HTTPTransport`` couldn't deliver a response, or stopped delivering its body.
public enum TransportError: Error {
    /// The connection to the server couldn't be opened, or closed before the response was complete.
    case connectionFailed
    /// Opening the connection, its TLS or proxy handshake, or a read or write on it took longer
    /// than the transport allows.
    case timedOut
    /// The request was cancelled: the task waiting for the response, or reading its body, was
    /// cancelled, or the HTTP client cancelled the request itself.
    case cancelled
    /// The request can't be sent: its scheme isn't `http` or `https`, it has no authority, or its
    /// URL or header fields aren't valid.
    case invalidRequest
    /// The server redirected the request more times than the transport follows, or back to a URL it
    /// had already visited.
    case tooManyRedirects
    /// The server's response isn't valid HTTP.
    case invalidResponse
}

#endif
