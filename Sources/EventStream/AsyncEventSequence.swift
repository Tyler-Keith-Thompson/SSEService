/// The events of an asynchronous sequence of `text/event-stream` chunks, each delivered as soon as
/// the chunk that completes it arrives.
///
/// Reach it through the `events` property of any asynchronous sequence of byte chunks. An
/// ``EventStreamParser`` reads the chunks, so they may be split anywhere. When the base sequence
/// ends, the event it cut off is discarded and the sequence ends; when the base throws, the
/// sequence throws the same error.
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

    fileprivate init(_ base: Base) {
        self.base = base
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator())
    }

    /// The iterator of an ``AsyncEventSequence``.
    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = Event
        public typealias Failure = Base.Failure

        /// The base's iterator, or `nil` once the base has ended or thrown.
        private var base: Base.AsyncIterator?
        private var parser = EventStreamParser()
        /// The events of the last chunk not yet returned. One chunk can complete several events,
        /// and each `next()` returns one.
        private var pending = [Event]().makeIterator()

        /// The stream's last event ID: the value of the most recent `id:` field before a blank
        /// line, or empty when the stream has set none. A reconnect sends it in `Last-Event-ID`.
        ///
        /// It updates as soon as the chunk holding the blank line is read, so it can run ahead of
        /// the events returned so far, and it is set by blocks with no `data:` that never become
        /// events. It stays readable after the stream ends or throws.
        public var lastEventID: String { parser.lastEventID }

        /// The stream's reconnection time, from the most recent valid `retry:` field, or `nil`
        /// when the stream has set none.
        ///
        /// It updates as soon as the chunk holding the field is read, so it can run ahead of the
        /// events returned so far. It stays readable after the stream ends or throws.
        public var reconnectionTime: Duration? { parser.reconnectionTime }

        fileprivate init(base: Base.AsyncIterator) {
            self.base = base
        }

        /// The next event, reading only as many chunks as it takes to complete it.
        ///
        /// - Parameter actor: The actor to run the base's `next(isolation:)` on.
        /// - Returns: The next event, or `nil` when the base has ended.
        /// - Throws: The base's error, after which every call returns `nil`.
        /// - Complexity: O(*n*) in the bytes of the chunks read.
        public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(Failure) -> Event? {
            while true {
                if let event = pending.next() {
                    return event
                }
                let chunk: Base.Element?
                do {
                    chunk = try await base?.next(isolation: actor)
                } catch {
                    end()
                    throw error
                }
                guard let chunk else {
                    end()
                    return nil
                }
                pending = parser.parse(chunk).makeIterator()
            }
        }

        /// The next event, reading only as many chunks as it takes to complete it.
        ///
        /// - Returns: The next event, or `nil` when the base has ended.
        /// - Throws: The base's error, after which every call returns `nil`.
        public mutating func next() async throws(Failure) -> Event? {
            try await next(isolation: nil)
        }

        /// Ends the stream: no further chunk is read, and the event in progress is discarded.
        private mutating func end() {
            base = nil
            parser.finish()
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
        AsyncEventSequence(self)
    }
}
