// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import HTTPTypes

// Flat cases that mirror TransportError's, rather than a `transport(TransportError)` case, because
// errors here are payload-free (AGENTS.md, Errors) but for unexpectedStatus's status, and a single
// `catch` stays exhaustive over one enum. Throwing TransportError and this type side by side isn't
// possible under typed throws. The transport's `cancelled` has no mirror: the iterating task's cancellation ends the sequence
// instead (see EventSourceSequence), and a `cancelled` in a task that isn't is a dropped
// connection, `connectionFailed`.
/// Why an ``EventSourceSequence`` ended.
public enum EventSourceError: Error, Hashable {
    /// The response's status isn't 200 OK. The stream isn't retried.
    ///
    /// The one case with a payload, an exception to the rule that errors carry none: the status is
    /// the one fact a caller needs to choose between refreshing credentials (`401 Unauthorized`),
    /// backing off (`503 Service Unavailable`) and giving up (`404 Not Found`). Only the status is
    /// carried, never the response's header fields or body, which may hold secrets.
    ///
    /// Statuses compare by their code alone, so `catch .unexpectedStatus(.unauthorized)` matches
    /// any reason phrase.
    case unexpectedStatus(HTTPResponse.Status)
    /// The response's `Content-Type` is missing, or its media type isn't `text/event-stream`. The
    /// stream isn't retried.
    case unexpectedContentType
    /// The connection to the server couldn't be opened, or closed before the response was complete,
    /// or the transport ended the request as cancelled while the iterating task wasn't. The event
    /// source reconnects, and throws it only once its strategy stops.
    case connectionFailed
    /// Opening the connection, its TLS or proxy handshake, or a read or write on it took longer
    /// than the transport allows. The event source reconnects, and throws it only once its strategy
    /// stops.
    case timedOut
    /// The request can't be sent: its scheme isn't `http` or `https`, it has no authority, or its
    /// URL or header fields aren't valid. The stream isn't retried.
    case invalidRequest
    /// The server redirected the request more times than the transport follows, or back to a URL it
    /// had already visited. The stream isn't retried.
    case tooManyRedirects
    /// The server's response isn't valid HTTP. The event source reconnects, and throws it only once
    /// its strategy stops.
    case invalidResponse
    /// A modifier from ``EventSourceSequence/modifyingRequest(_:)`` threw while the iterating task
    /// wasn't cancelled, so nothing was sent. The stream isn't retried.
    case requestModificationFailed
    /// The decoder of a ``DecodedEventSourceSequence`` couldn't decode an event's data into the
    /// type asked for. The sequence ends; the stream isn't retried.
    case undecodableData
    /// A line of the stream held more bytes than the limit set with
    /// ``EventSourceSequence/limitingLineLength(to:)``. The events before it are delivered, then
    /// the sequence ends; the stream isn't retried, since the same server would likely send the
    /// same line again.
    case lineTooLong
}

#endif
