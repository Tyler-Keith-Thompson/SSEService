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
    /// iteration sends the request again.
    ///
    /// - Parameters:
    ///   - request: The method, URL and header fields to send.
    ///   - body: The request's body, or `nil` to send none.
    /// - Returns: The response's events, a sequence that throws ``EventSourceError`` when the
    ///   response isn't an event stream or the connection fails.
    func events(for request: HTTPRequest, body: [UInt8]?) -> EventSourceSequence
}
