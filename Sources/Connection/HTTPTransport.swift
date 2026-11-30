// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import HTTPTypes
import Mockable

/// Sends an HTTP request and streams back its response: the head once it arrives, then the body's
/// bytes chunk by chunk as they arrive.
///
/// The transport is the seam between the event stream and the network. It speaks HTTP alone, so
/// nothing about Server-Sent Events, and no type of the client library behind it, appears here.
/// Tests replace it with `MockHTTPTransport`, which `@Mockable` generates in debug builds.
@Mockable
public protocol HTTPTransport: Sendable {
    /// Sends a request and returns its response as soon as the head arrives, with the body still
    /// streaming.
    ///
    /// - Parameters:
    ///   - request: The method, URL and header fields to send.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's head and its body's chunks, each delivered as it arrives.
    /// - Throws: ``TransportError`` when no response head arrives.
    func send(_ request: HTTPRequest, body: [UInt8]?) async throws(TransportError) -> StreamingResponse
}

#endif
