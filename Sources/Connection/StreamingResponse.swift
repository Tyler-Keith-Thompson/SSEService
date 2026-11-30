// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import HTTPTypes

/// An HTTP response whose head has arrived and whose body is still arriving.
///
/// ```swift
/// let response = try await transport.send(request, body: nil)
/// guard response.head.status == .ok else { return }
/// for try await chunk in response.body {
///     print(chunk.count)
/// }
/// ```
public struct StreamingResponse: Sendable {
    /// The status and header fields.
    public let head: HTTPResponse
    /// The body's bytes, in the chunks they arrived in.
    public let body: Body

    /// Creates a response from its head and the body that follows it.
    ///
    /// - Parameters:
    ///   - head: The status and header fields.
    ///   - body: The body's chunks.
    public init(head: HTTPResponse, body: Body) {
        self.head = head
        self.body = body
    }
}

#endif
