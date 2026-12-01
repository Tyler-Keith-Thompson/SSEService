// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

// Re-exported because the event source throws HTTPErrors' errors for a 4xx or 5xx, which callers
// match by their constants (`catch .clientError(.unauthorized)`) and read the details of
// (`error.details(receivedAt:)`) with no import of their own.
@_exported import HTTPErrors
import HTTPTypes

// Flat cases that mirror TransportError's, rather than a `transport(TransportError)` case, because
// errors here are payload-free (AGENTS.md, Errors) but for the response's status, and a single
// `catch` stays exhaustive over one enum. Throwing TransportError and this type side by side isn't
// possible under typed throws. The transport's `cancelled` has no mirror: the iterating task's cancellation ends the sequence
// instead (see EventSourceSequence), and a `cancelled` in a task that isn't is a dropped
// connection, `connectionFailed`.
//
// A status splits three ways: HTTPErrors' own errors for a 4xx and a 5xx, so callers match their
// constants and read Retry-After or WWW-Authenticate through `details(receivedAt:)`, and the bare
// status for the rest, which HTTPErrors can't hold. One `unexpectedStatus(any HTTPError)` case was
// rejected: it can't hold a 204 or a 3xx, and `any HTTPError` isn't Hashable. Carrying the whole
// response and request was rejected too: header fields (Set-Cookie, Authorization), a query
// (`?access_token=`, the usual way to authenticate an event source) and the body may hold secrets.
// So the errors keep only the fields `details` reads, and the request's method, scheme, host, port
// and path, the parts the logs show (Connection's `withoutCredentials`); HTTPErrors' initializers need a request, a URL and data.
/// Why an ``EventSourceSequence`` ended.
public enum EventSourceError: Error, Hashable {
    /// The response's status is a client error, 400 through 499. The stream isn't retried.
    ///
    /// HTTPErrors' constants compare by status alone, so `catch .clientError(.unauthorized)`
    /// matches any 401. The error's response holds the status and only the header fields
    /// `details(receivedAt:)` reads: `WWW-Authenticate`, `Proxy-Authenticate`, `Retry-After`,
    /// `Allow`, `Content-Range` and `Upgrade`. Its request and URL hold the method, scheme, host,
    /// port and path sent, before any redirect the transport followed, without user information,
    /// query or header fields. Its data is empty, as the body isn't read.
    case clientError(HTTPClientError)
    /// The response's status is a server error, 500 through 599. The stream isn't retried.
    ///
    /// HTTPErrors' constants compare by status alone, so `catch .serverError(.serviceUnavailable)`
    /// matches any 503. The error holds the same parts as ``clientError(_:)``'s, so
    /// `details(receivedAt:)` reads a 503's `Retry-After`. Its request and URL are the ones sent,
    /// before any redirect the transport followed.
    case serverError(HTTPServerError)
    /// The response's status is neither 200 OK nor an error: a 1xx, another 2xx, a 3xx the
    /// transport didn't follow, or a code outside 100 through 599. The stream isn't retried.
    ///
    /// Only the status is carried. Statuses compare by their code alone, so
    /// `catch .unexpectedStatus(.noContent)` matches any reason phrase.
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
