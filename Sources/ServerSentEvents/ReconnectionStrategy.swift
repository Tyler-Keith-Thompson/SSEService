// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

/// How long an ``EventSourceSequence`` waits before it reconnects, and when it stops.
///
/// An event source reconnects when its stream's body ends, and when its connection fails in a way
/// that may pass: ``EventSourceError/connectionFailed``, ``EventSourceError/timedOut`` and
/// ``EventSourceError/invalidResponse``. Before each reconnect it asks its strategy how long to
/// wait. A response that isn't an event stream, a request that can't be sent, too many redirects
/// and a request modifier that throws end the sequence without asking.
///
/// Pick one with ``EventSourceSequence/reconnecting(with:)``:
///
/// ```swift
/// for try await event in eventSource.get(url).reconnecting(with: .exponentialBackoff()) {
///     print(event.data)
/// }
/// ```
///
/// ``ReconnectionStrategy/reconnectionTime`` is the default. Each iteration of a sequence gets its own copy of the
/// strategy, so a strategy that keeps state as it is asked (a random number generator) starts over
/// with every iteration.
public protocol ReconnectionStrategy: Sendable {
    /// The wait before a reconnection attempt, or `nil` to stop reconnecting.
    ///
    /// - Parameters:
    ///   - attempt: Which attempt in a row the wait comes before, counting from 1: the first
    ///     reconnect after a stream was last open, or after the sequence's first connection
    ///     failed, then 2 when that attempt failed too, and so on. It starts again from 1 once a
    ///     200 event-stream response delivers the first bytes of its body, so a server that
    ///     accepts the connection and closes it at once still counts as failing.
    ///   - reconnectionTime: The server's reconnection time, from the most recent valid `retry:`
    ///     field of any stream so far, or `nil` when none has sent one.
    /// - Returns: How long to wait before connecting again, or `nil` to stop. When the strategy
    ///   stops, the sequence ends after a body that ended, and throws the error of a connection
    ///   that failed.
    mutating func delay(forAttempt attempt: Int, reconnectionTime: Duration?) -> Duration?
}

#endif
