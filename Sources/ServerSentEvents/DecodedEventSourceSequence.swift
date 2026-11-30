// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import Afluent
import EventStream
import Foundation

/// The values an ``EventSourceSequence``'s events hold, each decoded from an event's `data` as
/// soon as that event arrives.
///
/// Make one with ``EventSourceSequence/decoded(as:)`` for JSON, or
/// ``EventSourceSequence/decoded(as:decoder:)`` for any other format:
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
/// Every event becomes one value: the decoder gets the event's `data` as UTF-8 bytes, and nothing
/// is read ahead or held back. The sequence is as lazy as the events it decodes, and reconnects as
/// they do.
///
/// An event whose data the decoder can't decode ends the sequence with
/// ``EventSourceError/undecodableData``; after it, `next()` returns `nil`. Errors of the events
/// themselves pass through unchanged.
public struct DecodedEventSourceSequence<Value: Decodable & Sendable, Decoder: TopLevelDecoder & Sendable>: AsyncSequence, Sendable where Decoder.Input == Data {
    public typealias Element = Value
    public typealias Failure = EventSourceError

    private let events: EventSourceSequence
    private let decoder: Decoder

    init(events: EventSourceSequence, decoder: Decoder) {
        self.events = events
        self.decoder = decoder
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(events: events.makeAsyncIterator(), decoder: decoder)
    }

    /// The iterator of a ``DecodedEventSourceSequence``.
    public struct AsyncIterator: AsyncIteratorProtocol {
        public typealias Element = Value
        public typealias Failure = EventSourceError

        // Optional so that an error ends the sequence for good: once it's nil, every later
        // next() returns nil without reading another event.
        private var events: EventSourceSequence.AsyncIterator?
        private let decoder: Decoder

        fileprivate init(events: EventSourceSequence.AsyncIterator, decoder: Decoder) {
            self.events = events
            self.decoder = decoder
        }

        /// The value the next event's data holds, as soon as that event arrives.
        ///
        /// - Parameter actor: The actor to run the events' `next(isolation:)` on.
        /// - Returns: The next value, or `nil` when the events have ended, the task was cancelled
        ///   or an earlier call threw.
        /// - Throws: ``EventSourceError/undecodableData`` when the decoder can't decode the event's
        ///   data, and any ``EventSourceError`` the events throw.
        public mutating func next(isolation actor: isolated (any Actor)? = #isolation) async throws(EventSourceError) -> Value? {
            guard var base = events else {
                return nil
            }
            // Taken out and put back rather than mutated in place, so a throw anywhere below
            // leaves `events` nil.
            events = nil
            guard let event = try await base.next(isolation: actor) else {
                return nil
            }
            let value = try event.decoded(as: Value.self, decoder: decoder)
            events = base
            return value
        }

        /// The value the next event's data holds, as soon as that event arrives.
        ///
        /// - Returns: The next value, or `nil` when the events have ended, the task was cancelled
        ///   or an earlier call threw.
        /// - Throws: ``EventSourceError/undecodableData`` when the decoder can't decode the event's
        ///   data, and any ``EventSourceError`` the events throw.
        public mutating func next() async throws(EventSourceError) -> Value? {
            try await next(isolation: nil)
        }
    }
}

extension Event {
    /// The value this event's data holds, decoded from its UTF-8 bytes.
    fileprivate func decoded<Value: Decodable, Decoder: TopLevelDecoder>(as type: Value.Type, decoder: Decoder) throws(EventSourceError) -> Value where Decoder.Input == Data {
        do {
            return try decoder.decode(type, from: Data(data.utf8))
        } catch {
            throw .undecodableData
        }
    }
}

#endif
