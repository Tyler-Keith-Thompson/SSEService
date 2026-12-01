/// The events of an asynchronous sequence of `text/event-stream` chunks, with a limit on the length
/// of a line, each delivered as soon as the chunk that completes it arrives.
///
/// Reach it through `events(maximumLineLength:)` on any asynchronous sequence of byte chunks. It
/// reads the chunks as ``AsyncEventSequence`` does, and also ends, throwing
/// ``Failure/lineTooLong``, once a line holds more bytes than the limit, ended or not. The events
/// completed before that line are delivered first. Set a limit when the server isn't trusted: a
/// stream that never ends a line is otherwise held in memory without bound.
///
/// ```swift
/// for try await event in chunks.events(maximumLineLength: 64 * 1024) {
///     print(event.data)
/// }
/// ```
public struct BoundedAsyncEventSequence<Base: AsyncSequence>: AsyncSequence where Base.Element: Collection<UInt8> {
    public typealias Element = Event

    // A case wrapping the base's error, rather than flat cases as errors here usually have, because
    // the base's error type is generic: typed throws can't throw it and LineTooLong side by side.
    /// Why a ``BoundedAsyncEventSequence`` ended before its base did.
    public enum Failure: Error {
        /// The base threw this error.
        case base(Base.Failure)
        /// A line held more bytes than the sequence's maximum line length.
        case lineTooLong
    }

    private let base: Base
    /// The last event ID the stream starts from.
    private let lastEventID: String
    /// The most bytes a line may hold, or `nil` for no limit, as ``AsyncEventSequence`` reads.
    private let maximumLineLength: Int?

    init(_ base: Base, lastEventID: String, maximumLineLength: Int?) {
        self.base = base
        self.lastEventID = lastEventID
        self.maximumLineLength = maximumLineLength
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator(), lastEventID: lastEventID, maximumLineLength: maximumLineLength)
    }

    /// The iterator of a ``BoundedAsyncEventSequence``.
    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = Event
        public typealias Failure = BoundedAsyncEventSequence.Failure

        /// Where the stream is: reading the base, ending with an error once the events before it
        /// are returned, or ended.
        private enum State {
            case reading(Base.AsyncIterator)
            case failing(Failure)
            case ended
        }

        private var state: State
        private var parser: EventStreamParser
        /// The events of the last chunk not yet returned. One chunk can complete several events,
        /// and each `next()` returns one.
        private var pending = [Event]().makeIterator()

        /// The stream's last event ID: the value of the most recent `id:` field before a blank
        /// line, or, when the stream has set none, the one the sequence started from (empty
        /// unless `events(lastEventID:maximumLineLength:)` set it). A reconnect sends it in
        /// `Last-Event-ID`.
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

        fileprivate init(base: Base.AsyncIterator, lastEventID: String, maximumLineLength: Int?) {
            state = .reading(base)
            parser = EventStreamParser(lastEventID: lastEventID, maximumLineLength: maximumLineLength)
        }

        /// The next event, reading only as many chunks as it takes to complete it.
        ///
        /// - Parameter actor: The actor to run the base's `next(isolation:)` on.
        /// - Returns: The next event, or `nil` when the base has ended.
        /// - Throws: ``Failure/base(_:)`` with the base's error, or ``Failure/lineTooLong`` after
        ///   the events before the line. Every later call returns `nil`.
        /// - Complexity: O(*n*) in the bytes of the chunks read.
        public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(Failure) -> Event? {
            while true {
                if let event = pending.next() {
                    return event
                }
                switch state {
                case .ended:
                    return nil
                case .failing(let failure):
                    state = .ended
                    throw failure
                case .reading(var base):
                    let chunk: Base.Element?
                    do {
                        chunk = try await base.next(isolation: actor)
                    } catch {
                        end()
                        throw .base(error)
                    }
                    guard let chunk else {
                        end()
                        return nil
                    }
                    state = .reading(base)
                    var events: [Event] = []
                    do throws(LineTooLong) {
                        try parser.parse(chunk, into: &events)
                    } catch {
                        // The parser has already finished the stream.
                        state = .failing(.lineTooLong)
                    }
                    pending = events.makeIterator()
                }
            }
        }

        /// The next event, reading only as many chunks as it takes to complete it.
        ///
        /// - Returns: The next event, or `nil` when the base has ended.
        /// - Throws: ``Failure/base(_:)`` with the base's error, or ``Failure/lineTooLong`` after
        ///   the events before the line. Every later call returns `nil`.
        public mutating func next() async throws(Failure) -> Event? {
            try await next(isolation: nil)
        }

        /// Ends the stream: no further chunk is read, and the event in progress is discarded.
        private mutating func end() {
            state = .ended
            parser.finish()
        }
    }
}

extension BoundedAsyncEventSequence: Sendable where Base: Sendable {}

extension BoundedAsyncEventSequence.Failure: Equatable where Base.Failure: Equatable {}

extension BoundedAsyncEventSequence.Failure: Hashable where Base.Failure: Hashable {}

extension AsyncSequence where Element: Collection<UInt8> {
    /// The `text/event-stream` events of these chunks of bytes, optionally starting from a last
    /// event ID, ending with an error once a line holds more than `maximumLineLength` bytes.
    ///
    /// - Parameters:
    ///   - lastEventID: The last event ID before the stream, such as one an earlier connection
    ///     saved and sent in `Last-Event-ID`, which events without an `id:` field carry until the
    ///     stream sets another. Empty by default, for none.
    ///   - maximumLineLength: The most bytes a line may hold, not counting its terminator.
    /// - Returns: The events, each delivered as soon as the chunk that completes it arrives.
    /// - Complexity: O(1); iterating reads each byte once.
    public func events(lastEventID: String = "", maximumLineLength: Int) -> BoundedAsyncEventSequence<Self> {
        BoundedAsyncEventSequence(self, lastEventID: lastEventID, maximumLineLength: maximumLineLength)
    }
}
