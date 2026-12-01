/// The events of an asynchronous sequence of `text/event-stream` chunks, each delivered as soon as
/// the chunk that completes it arrives.
///
/// Reach it through the `events` property of any asynchronous sequence of byte chunks. An
/// ``EventStreamParser`` reads the chunks, so they may be split anywhere. When the base sequence
/// ends, the event it cut off is discarded and the sequence ends; when the base throws, the
/// sequence throws the same error. A line may be any length; to limit it when the server isn't
/// trusted, read the chunks through ``BoundedAsyncEventSequence`` instead.
///
/// ```swift
/// for try await event in chunks.events {
///     print(event.data)
/// }
/// ```
public struct AsyncEventSequence<Base: AsyncSequence>: AsyncSequence where Base.Element: Collection<UInt8> {
    public typealias Element = Event
    public typealias Failure = Base.Failure

    private let base: Base
    /// The last event ID the stream starts from.
    private let lastEventID: String

    fileprivate init(_ base: Base, lastEventID: String) {
        self.base = base
        self.lastEventID = lastEventID
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(events: BoundedAsyncEventSequence(base, lastEventID: lastEventID, maximumLineLength: nil).makeAsyncIterator())
    }

    /// The iterator of an ``AsyncEventSequence``.
    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = Event
        public typealias Failure = Base.Failure

        // The bounded sequence's iterator with no limit, so the two share one reading loop and
        // differ only in the error they throw.
        private var events: BoundedAsyncEventSequence<Base>.AsyncIterator

        /// The stream's last event ID: the value of the most recent `id:` field before a blank
        /// line, or, when the stream has set none, the one the sequence started from (empty
        /// unless `events(lastEventID:)` set it). A reconnect sends it in `Last-Event-ID`.
        ///
        /// It updates as soon as the chunk holding the blank line is read, so it can run ahead of
        /// the events returned so far, and it is set by blocks with no `data:` that never become
        /// events. It stays readable after the stream ends or throws.
        public var lastEventID: String { events.lastEventID }

        /// The stream's reconnection time, from the most recent valid `retry:` field, or `nil`
        /// when the stream has set none.
        ///
        /// It updates as soon as the chunk holding the field is read, so it can run ahead of the
        /// events returned so far. It stays readable after the stream ends or throws.
        public var reconnectionTime: Duration? { events.reconnectionTime }

        fileprivate init(events: BoundedAsyncEventSequence<Base>.AsyncIterator) {
            self.events = events
        }

        /// The next event, reading only as many chunks as it takes to complete it.
        ///
        /// - Parameter actor: The actor to run the base's `next(isolation:)` on.
        /// - Returns: The next event, or `nil` when the base has ended.
        /// - Throws: The base's error, after which every call returns `nil`.
        /// - Complexity: O(*n*) in the bytes of the chunks read.
        public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(Failure) -> Event? {
            do throws(BoundedAsyncEventSequence<Base>.Failure) {
                return try await events.next(isolation: actor)
            } catch {
                switch error {
                case .base(let error):
                    throw error
                case .lineTooLong:
                    // Unreachable: `events` reads with no maximum line length, so its parser never
                    // throws LineTooLong. A trap beats a thrown error, which Base.Failure has no
                    // value for.
                    preconditionFailure("A stream with no maximum line length found a line too long")
                }
            }
        }

        /// The next event, reading only as many chunks as it takes to complete it.
        ///
        /// - Returns: The next event, or `nil` when the base has ended.
        /// - Throws: The base's error, after which every call returns `nil`.
        public mutating func next() async throws(Failure) -> Event? {
            try await next(isolation: nil)
        }
    }
}

extension AsyncEventSequence: Sendable where Base: Sendable {}

extension AsyncSequence where Element: Collection<UInt8> {
    /// The `text/event-stream` events of these chunks of bytes, each delivered as soon as the
    /// chunk that completes it arrives.
    ///
    /// - Complexity: O(1); iterating reads each byte once.
    public var events: AsyncEventSequence<Self> {
        AsyncEventSequence(self, lastEventID: "")
    }

    /// The `text/event-stream` events of these chunks of bytes, starting from a last event ID, each
    /// delivered as soon as the chunk that completes it arrives.
    ///
    /// Use it to resume a stream: events without an `id:` field carry `lastEventID` until the
    /// stream sets another, as they would had the earlier connection's stream gone on.
    ///
    /// - Parameter lastEventID: The last event ID before the stream, such as one an earlier
    ///   connection saved and sent in `Last-Event-ID`.
    /// - Returns: The events, each delivered as soon as the chunk that completes it arrives.
    /// - Complexity: O(1); iterating reads each byte once.
    public func events(lastEventID: String) -> AsyncEventSequence<Self> {
        AsyncEventSequence(self, lastEventID: lastEventID)
    }
}
