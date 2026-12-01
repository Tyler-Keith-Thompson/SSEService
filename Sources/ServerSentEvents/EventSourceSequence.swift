// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import Afluent
import EventStream
import Foundation
import HTTPTypes

/// The events an ``EventSource`` delivers for one request, each as soon as the bytes that complete
/// it arrive.
///
/// The sequence is lazy: nothing is sent until the first call to `next()`, so a caller can build
/// it, pass it on and compose operators over it before anything connects. Each iterator sends the
/// request again.
///
/// When the response's body ends, or the connection drops, the event the end cut off is discarded
/// and the sequence reconnects, as an event source does: it waits as its
/// ``ReconnectionStrategy`` says (by default the server's `retry:` time, else 3 seconds), then sends
/// the request again with the last event ID in `Last-Event-ID`, and goes on with the new
/// response's events. ``reconnecting(with:)`` picks another strategy; ``ReconnectionStrategy/never``
/// ends the sequence with its first body. ``modifyingRequest(_:)`` changes the request before
/// every send, the first and each reconnect, to add a fresh authorization token, say.
///
/// It ends without an error when the iterating task is cancelled, as no caller has a failure to
/// handle there, and when its strategy stops after a body that ended. Anything else that stops it
/// throws an ``EventSourceError``: a response that isn't an event stream, a request that can't be
/// sent or a request modifier that throws, at once, and a connection that fails once the strategy
/// stops reconnecting.
///
/// ```swift
/// for try await event in eventSource.get(url) {
///     print(event.type, event.data)
/// }
/// ```
///
/// Any asynchronous sequence of events becomes one, so a test can stub `MockEventSource` with
/// events from an `AsyncStream`.
public struct EventSourceSequence: AsyncSequence, Sendable {
    public typealias Element = Event
    public typealias Failure = EventSourceError

    /// Where the events come from: an event source's connection, whose reconnection strategy can
    /// change, a caller's own events, or a request that couldn't be built, which fails without
    /// connecting.
    private enum Source: Sendable {
        case connection(EventSourceConnection)
        // A case of its own rather than an optional failure on EventSourceConnection: without a
        // valid URL there is no HTTPRequest to hold, so a connection would need its request
        // optional too, and every send would check for it.
        case failed(EventSourceError)
        // An existential rather than a generic parameter, so EventSource returns one concrete type
        // that Mockable can stub. Its cost is a dynamic call per event.
        case events(any AsyncSequence<Event, EventSourceError> & Sendable)
    }

    private let source: Source

    /// Creates a sequence from events that may fail.
    ///
    /// - Parameter base: The events, in the order they arrive.
    /// - Complexity: O(1).
    public init(_ base: some AsyncSequence<Event, EventSourceError> & Sendable) {
        source = .events(base)
    }

    /// Creates a sequence from events that can't fail, such as an `AsyncStream`.
    ///
    /// - Parameter base: The events, in the order they arrive.
    /// - Complexity: O(1).
    public init(_ base: some AsyncSequence<Event, Never> & Sendable) {
        source = .events(Infallible(base: base))
    }

    /// Creates the sequence of an event source's connection.
    init(connection: EventSourceConnection) {
        source = .connection(connection)
    }

    /// Creates a sequence whose first `next()` throws an error, sending nothing, and that ends after
    /// it.
    init(failure: EventSourceError) {
        source = .failed(failure)
    }

    /// The same events, reconnecting as another strategy says when the body ends or the connection
    /// drops.
    ///
    /// ```swift
    /// let reply = eventSource.post(url, body: prompt).reconnecting(with: .never)
    /// ```
    ///
    /// A sequence made from events of your own, or from a shortcut whose URL can't be sent, doesn't
    /// connect, so it comes back unchanged.
    ///
    /// - Parameter strategy: How long to wait before each reconnect, and when to stop.
    /// - Returns: The sequence, with `strategy` in place of its own.
    /// - Complexity: O(1).
    public func reconnecting(with strategy: some ReconnectionStrategy) -> EventSourceSequence {
        switch source {
        case .connection(let connection):
            EventSourceSequence(connection: connection.reconnecting(with: strategy))
        case .events, .failed:
            self
        }
    }

    /// The same events, with the request changed before every send: the first connection and each
    /// reconnect.
    ///
    /// ```swift
    /// let events = eventSource.get(url).modifyingRequest { request in
    ///     var request = request
    ///     request.headerFields[.authorization] = "Bearer \(try await tokens.current())"
    ///     return request
    /// }
    /// ```
    ///
    /// A modifier gets the request as the event source would send it, with `Accept`,
    /// `Cache-Control` and the reconnect's `Last-Event-ID` already set, so it can read or replace
    /// any field. Modifiers run in the order they were added, each given the one before's request,
    /// and each runs again before every send, so one that fetches a token sends a fresh one on
    /// reconnect.
    ///
    /// A modifier that throws ends the sequence with ``EventSourceError/requestModificationFailed``
    /// before anything is sent, without reconnecting. One that throws while the iterating task is
    /// cancelled ends it without an error, as cancellation does.
    ///
    /// A sequence made from events of your own, or from a shortcut whose URL can't be sent, doesn't
    /// connect, so it comes back unchanged.
    ///
    /// - Parameter modify: Returns the request to send, given the one the event source would.
    /// - Returns: The sequence, with `modify` run after its other modifiers.
    /// - Complexity: O(*m*), where *m* is the number of modifiers the sequence already has.
    public func modifyingRequest(_ modify: @escaping @Sendable (HTTPRequest) async throws -> HTTPRequest) -> EventSourceSequence {
        switch source {
        case .connection(let connection):
            EventSourceSequence(connection: connection.modifyingRequest(modify))
        case .events, .failed:
            self
        }
    }

    /// The same events, ending with ``EventSourceError/lineTooLong`` once a line of the stream holds
    /// more than `maximum` bytes.
    ///
    /// ```swift
    /// let events = eventSource.get(url).limitingLineLength(to: 64 * 1024)
    /// ```
    ///
    /// The standard sets no limit on a line's length, so without one a server that never ends a
    /// line makes the event source hold it in memory without bound. Set one when the server isn't
    /// trusted. A line is counted in bytes, without its terminator, as soon as they arrive, so one
    /// that never ends is caught too. The events before it are delivered, then the sequence ends
    /// without reconnecting. A later call replaces the limit.
    ///
    /// A sequence made from events of your own, or from a shortcut whose URL can't be sent, doesn't
    /// connect, so it comes back unchanged.
    ///
    /// - Parameter maximum: The most bytes a line may hold.
    /// - Returns: The sequence, with `maximum` as its limit.
    /// - Complexity: O(1).
    public func limitingLineLength(to maximum: Int) -> EventSourceSequence {
        switch source {
        case .connection(let connection):
            EventSourceSequence(connection: connection.limitingLineLength(to: maximum))
        case .events, .failed:
            self
        }
    }

    /// The values the events' data holds, decoded as JSON.
    ///
    /// ```swift
    /// struct Score: Decodable, Sendable {
    ///     let team: String
    ///     let points: Int
    /// }
    ///
    /// for try await score in eventSource.get(url).decoded(as: Score.self) {
    ///     print(score.team, score.points)
    /// }
    /// ```
    ///
    /// Each event's `data` is decoded by a `JSONDecoder` with its default strategies as soon as the
    /// event arrives. ``decoded(as:decoder:)`` takes a decoder configured otherwise, or one for
    /// another format.
    ///
    /// - Parameter type: The type each event's data holds.
    /// - Returns: The values, in the order their events arrive. An event whose data isn't JSON for
    ///   `type` ends them with ``EventSourceError/undecodableData``.
    /// - Complexity: O(1).
    public func decoded<Value: Decodable & Sendable>(as type: Value.Type) -> DecodedEventSourceSequence<Value, JSONDecoder> {
        decoded(as: type, decoder: JSONDecoder())
    }

    /// The values the events' data holds, decoded by a decoder you supply.
    ///
    /// ```swift
    /// let decoder = JSONDecoder()
    /// decoder.keyDecodingStrategy = .convertFromSnakeCase
    /// let scores = eventSource.get(url).decoded(as: Score.self, decoder: decoder)
    /// ```
    ///
    /// Any type that conforms to Afluent's `TopLevelDecoder` with `Data` as its input decodes
    /// events, so a format of your own needs only that conformance. The decoder gets each event's
    /// `data` as UTF-8 bytes, as soon as the event arrives. Next to `import Combine`, spell the
    /// protocol `Afluent.TopLevelDecoder`, as Combine declares one of the same name.
    ///
    /// Call ``reconnecting(with:)`` and ``modifyingRequest(_:)`` first: the decoded sequence
    /// doesn't have them.
    ///
    /// - Parameters:
    ///   - type: The type each event's data holds.
    ///   - decoder: Decodes each event's data into a `Value`.
    /// - Returns: The values, in the order their events arrive. An event whose data `decoder`
    ///   throws on ends them with ``EventSourceError/undecodableData``.
    /// - Complexity: O(1).
    public func decoded<Value: Decodable & Sendable, Decoder: TopLevelDecoder & Sendable>(as type: Value.Type, decoder: Decoder) -> DecodedEventSourceSequence<Value, Decoder> where Decoder.Input == Data {
        DecodedEventSourceSequence(events: self, decoder: decoder)
    }

    public func makeAsyncIterator() -> AsyncIterator {
        switch source {
        case .connection(let connection):
            AsyncIterator(base: connection.makeAsyncIterator())
        case .events(let events):
            AsyncIterator(base: events.makeAsyncIterator())
        case .failed(let failure):
            AsyncIterator(base: FailingIterator(failure: failure))
        }
    }

    /// The iterator of an ``EventSourceSequence``.
    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = Event
        public typealias Failure = EventSourceError

        private var base: any AsyncIteratorProtocol<Event, EventSourceError>

        fileprivate init(base: any AsyncIteratorProtocol<Event, EventSourceError>) {
            self.base = base
        }

        /// The next event, as soon as the bytes that complete it arrive.
        ///
        /// - Parameter actor: The actor to run the base's `next(isolation:)` on.
        /// - Returns: The next event, or `nil` when the stream has ended or the task was cancelled.
        /// - Throws: ``EventSourceError`` when the response isn't an event stream, the request
        ///   can't be sent or a request modifier throws, or the connection fails and the strategy
        ///   stops reconnecting.
        public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(EventSourceError) -> Event? {
            try await base.next(isolation: actor)
        }

        /// The next event, as soon as the bytes that complete it arrive.
        ///
        /// - Returns: The next event, or `nil` when the stream has ended or the task was cancelled.
        /// - Throws: ``EventSourceError`` when the response isn't an event stream, the request
        ///   can't be sent or a request modifier throws, or the connection fails and the strategy
        ///   stops reconnecting.
        public mutating func next() async throws(EventSourceError) -> Event? {
            try await next(isolation: nil)
        }
    }
}

// The same adapter as StreamingResponse.Body's in Connection, for events instead of chunks. A few
// lines duplicated cost less than a shared generic type for two call sites in different modules.
/// Events that can't fail, seen as events that fail with ``EventSourceError``, so both kinds fit
/// one ``EventSourceSequence``.
private struct Infallible<Base: AsyncSequence<Event, Never> & Sendable>: AsyncSequence, Sendable {
    typealias Element = Event
    typealias Failure = EventSourceError

    let base: Base

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator())
    }

    struct AsyncIterator: AsyncIteratorProtocol {
        typealias Element = Event
        typealias Failure = EventSourceError

        var base: Base.AsyncIterator

        mutating func next(isolation actor: isolated (any Actor)?) async throws(EventSourceError) -> Event? {
            await base.next(isolation: actor)
        }

        mutating func next() async throws(EventSourceError) -> Event? {
            await base.next(isolation: nil)
        }
    }
}

/// The iterator of a sequence whose request couldn't be built: its first `next()` throws the
/// failure, and every later one returns `nil`.
private struct FailingIterator: AsyncIteratorProtocol {
    typealias Element = Event
    typealias Failure = EventSourceError

    var failure: EventSourceError?

    mutating func next(isolation actor: isolated (any Actor)?) async throws(EventSourceError) -> Event? {
        guard let failure else {
            return nil
        }
        self.failure = nil
        throw failure
    }

    mutating func next() async throws(EventSourceError) -> Event? {
        try await next(isolation: nil)
    }
}

#endif
