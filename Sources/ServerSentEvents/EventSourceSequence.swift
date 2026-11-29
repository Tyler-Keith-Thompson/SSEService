import EventStream

/// The events an ``EventSource`` delivers for one request, each as soon as the bytes that complete
/// it arrive.
///
/// The sequence is lazy: nothing is sent until the first call to `next()`, so a caller can build
/// it, pass it on and compose operators over it before anything connects. Each iterator sends the
/// request again.
///
/// It ends when the response's body ends, discarding an event the end cut off. It ends the same
/// way, without an error, when the iterating task is cancelled, as no caller has a failure to
/// handle there. Anything else that stops it throws an ``EventSourceError``: a response that isn't
/// an event stream, or a connection that fails.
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

    // An existential rather than a generic parameter, so EventSource returns one concrete type that
    // Mockable can stub. Its cost is a dynamic call per event.
    private let base: any AsyncSequence<Event, EventSourceError> & Sendable

    /// Creates a sequence from events that may fail.
    ///
    /// - Parameter base: The events, in the order they arrive.
    /// - Complexity: O(1).
    public init(_ base: some AsyncSequence<Event, EventSourceError> & Sendable) {
        self.base = base
    }

    /// Creates a sequence from events that can't fail, such as an `AsyncStream`.
    ///
    /// - Parameter base: The events, in the order they arrive.
    /// - Complexity: O(1).
    public init(_ base: some AsyncSequence<Event, Never> & Sendable) {
        self.base = Infallible(base: base)
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator())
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
        /// - Throws: ``EventSourceError`` when the response isn't an event stream or the connection
        ///   fails.
        public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(EventSourceError) -> Event? {
            try await base.next(isolation: actor)
        }

        /// The next event, as soon as the bytes that complete it arrive.
        ///
        /// - Returns: The next event, or `nil` when the stream has ended or the task was cancelled.
        /// - Throws: ``EventSourceError`` when the response isn't an event stream or the connection
        ///   fails.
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
