// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import HTTPTypes
import Mockable

/// A Server-Sent Events client: it sends an HTTP request and delivers the `text/event-stream`
/// response as events, each one as soon as the bytes that complete it arrive.
///
/// Resolve one from `Container.eventSource`. The method shortcuts (``get(_:headerFields:body:)``,
/// ``post(_:headerFields:body:)`` and the rest) build the request for you:
///
/// ```swift
/// @Injected(Container.eventSource) var eventSource: EventSource
///
/// for try await event in eventSource.get(url) {
///     print(event.data)
/// }
/// ```
///
/// Tests replace it with `MockEventSource`, which `@Mockable` generates in debug builds.
@Mockable
public protocol EventSource: Sendable {
    /// The events of the response to a request, connecting only once they are iterated.
    ///
    /// The request is sent with `Accept: text/event-stream` and `Cache-Control: no-cache`, which
    /// replace any values of those fields it already has; its other fields go as they are. Each
    /// iteration sends the request again. When the body ends or the connection drops, the
    /// sequence reconnects, sending the last event ID in `Last-Event-ID`; a `Last-Event-ID` the
    /// request has is the one sent until the server sets another.
    ///
    /// - Parameters:
    ///   - request: The method, URL and header fields to send.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The events of the response and of each reconnect, a sequence that throws
    ///   ``EventSourceError`` when a response isn't an event stream, the request can't be sent or a
    ///   request modifier throws, or the connection fails and its ``ReconnectionStrategy`` stops
    ///   reconnecting.
    func events(for request: HTTPRequest, body: [UInt8]?) -> EventSourceSequence
}

#endif
