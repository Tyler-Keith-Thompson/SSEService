// DecodedEventSourceSequence over events a test supplies through an AsyncStream, so nothing touches
// the network. Each test is self-contained. No test sleeps: an AsyncStream's continuation hands the
// sequence exactly the events a test yields.

// Not on WASI, which doesn't build ServerSentEvents.
#if !os(WASI)

import Afluent
import EventStream
import Foundation
import Generators
import PropertyBased
import Sampling
import ServerSentEvents
import SSEServiceTestSupport
import Testing

@Suite("DecodedEventSourceSequence", .timeLimit(.minutes(1)))
struct DecodedEventSourceSequenceTests {
    @Test("Events holding JSON decode into values in the order they arrive")
    func decodesJSONInOrder() async throws {
        struct Score: Codable, Hashable, Sendable {
            let team: String
            let points: Int
        }
        let expected = [Score(team: "red", points: 3), Score(team: "blue", points: 0), Score(team: "red", points: -1)]
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(type: "score", data: #"{"team":"red","points":3}"#))
        continuation.yield(Event(data: #"{"points":0,"team":"blue"}"#))
        continuation.yield(Event(type: "score", data: #"{"team":"red","points":-1}"#, id: "9"))
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Score.self)

        var actual: [Score] = []
        for try await score in sut {
            actual.append(score)
        }

        #expect(actual == expected)
    }

    @Test("An event's value is delivered as soon as the event arrives, before the next one exists")
    func deliversWithoutWaitingForMore() async throws {
        let expected = 42
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: "42"))
        let sut = EventSourceSequence(events).decoded(as: Int.self)
        var iterator = sut.makeAsyncIterator()

        let actual = try await iterator.next()

        #expect(actual == expected)
        // Finished only after the value arrived, so a decoder that read ahead would hang here.
        continuation.finish()
    }

    @Test("An event whose data isn't JSON for the type throws undecodableData, and the sequence then ends")
    func malformedJSONThrowsAndEnds() async throws {
        struct Score: Codable, Hashable, Sendable {
            let team: String
            let points: Int
        }
        let expectedValues = [Score(team: "red", points: 3)]
        let expectedError = EventSourceError.undecodableData
        let expectedAfter: Score? = nil
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: #"{"team":"red","points":3}"#))
        continuation.yield(Event(data: #"{"team":"red","points":"#))
        continuation.yield(Event(data: #"{"team":"blue","points":1}"#))
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Score.self)
        var iterator = sut.makeAsyncIterator()

        var actualValues: [Score] = []
        var actualError: EventSourceError?
        do throws(EventSourceError) {
            while let score = try await iterator.next() {
                actualValues.append(score)
            }
        } catch {
            actualError = error
        }
        let actualAfter = try await iterator.next()

        #expect(actualValues == expectedValues)
        #expect(actualError == expectedError)
        #expect(actualAfter == expectedAfter)
    }

    @Test("Valid JSON of the wrong shape throws undecodableData")
    func wrongShapeThrows() async {
        struct Score: Codable, Hashable, Sendable {
            let team: String
            let points: Int
        }
        let expectedError = EventSourceError.undecodableData
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: #"{"team":"red"}"#))
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Score.self)

        var actualError: EventSourceError?
        do throws(EventSourceError) {
            for try await _ in sut {}
        } catch {
            actualError = error
        }

        #expect(actualError == expectedError)
    }

    @Test("An event with empty data throws undecodableData from the JSON decoder")
    func emptyDataThrows() async {
        let expectedError = EventSourceError.undecodableData
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: ""))
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Int.self)

        var actualError: EventSourceError?
        do throws(EventSourceError) {
            for try await _ in sut {}
        } catch {
            actualError = error
        }

        #expect(actualError == expectedError)
    }

    @Test("A caller's TopLevelDecoder for another format decodes events without any change to the library")
    func callerSuppliedDecoder() async throws {
        // A format of the test's own: one `key=value` line per event, decoded into any type whose
        // two properties are strings named key and value, by handing JSONDecoder the pair.
        struct KeyValueDecoder: TopLevelDecoder, Sendable {
            struct MissingSeparator: Error {}

            func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
                let line = String(decoding: data, as: UTF8.self)
                guard let separator = line.firstIndex(of: "=") else {
                    throw MissingSeparator()
                }
                let pair = ["key": String(line[..<separator]), "value": String(line[line.index(after: separator)...])]
                return try JSONDecoder().decode(type, from: JSONEncoder().encode(pair))
            }
        }
        struct Setting: Decodable, Hashable, Sendable {
            let key: String
            let value: String
        }
        let expectedValues = [Setting(key: "theme", value: "dark"), Setting(key: "query", value: "a=b")]
        let expectedError = EventSourceError.undecodableData
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: "theme=dark"))
        continuation.yield(Event(data: "query=a=b"))
        continuation.yield(Event(data: "no separator"))
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Setting.self, decoder: KeyValueDecoder())

        var actualValues: [Setting] = []
        var actualError: EventSourceError?
        do throws(EventSourceError) {
            for try await setting in sut {
                actualValues.append(setting)
            }
        } catch {
            actualError = error
        }

        #expect(actualValues == expectedValues)
        #expect(actualError == expectedError)
    }

    @Test("A configured JSONDecoder passed as the decoder is the one that decodes")
    func configuredJSONDecoder() async throws {
        struct Reading: Decodable, Hashable, Sendable {
            let sensorName: String
        }
        let expected = [Reading(sensorName: "porch")]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: #"{"sensor_name":"porch"}"#))
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Reading.self, decoder: decoder)

        var actual: [Reading] = []
        for try await reading in sut {
            actual.append(reading)
        }

        #expect(actual == expected)
    }

    @Test("An EventSourceError from the events passes through unchanged, after the values before it, and the sequence then ends")
    func upstreamErrorPassesThrough() async throws {
        // A base whose Failure is EventSourceError, which AsyncThrowingStream's `any Error` can't
        // show: one event, then unexpectedStatus on every later call.
        struct Events: AsyncSequence, Sendable {
            let event: Event

            func makeAsyncIterator() -> Iterator { Iterator(event: event) }

            struct Iterator: AsyncIteratorProtocol {
                var event: Event?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(EventSourceError) -> Event? {
                    guard let event else { throw .unexpectedStatus(.badGateway) }
                    self.event = nil
                    return event
                }

                mutating func next() async throws(EventSourceError) -> Event? {
                    try await next(isolation: nil)
                }
            }
        }
        let expectedValues = [7]
        let expectedError = EventSourceError.unexpectedStatus(.badGateway)
        let expectedAfter: Int? = nil
        let sut = EventSourceSequence(Events(event: Event(data: "7"))).decoded(as: Int.self)
        var iterator = sut.makeAsyncIterator()

        var actualValues: [Int] = []
        var actualError: EventSourceError?
        do throws(EventSourceError) {
            while let value = try await iterator.next() {
                actualValues.append(value)
            }
        } catch {
            actualError = error
        }
        let actualAfter = try await iterator.next()

        #expect(actualValues == expectedValues)
        #expect(actualError == expectedError)
        #expect(actualAfter == expectedAfter)
    }

    @Test("Empty events decode into no values")
    func emptyEvents() async throws {
        let expected: [Int] = []
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Int.self)

        var actual: [Int] = []
        for try await value in sut {
            actual.append(value)
        }

        #expect(actual == expected)
    }

    @Test("One event decodes into one value")
    func oneEvent() async throws {
        let expected = ["only"]
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: #""only""#))
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: String.self)

        var actual: [String] = []
        for try await value in sut {
            actual.append(value)
        }

        #expect(actual == expected)
    }

    @Test("Each iteration decodes the events from the start")
    func iteratesAgain() async throws {
        struct Events: AsyncSequence, Sendable {
            func makeAsyncIterator() -> Iterator { Iterator() }

            struct Iterator: AsyncIteratorProtocol {
                var remaining = ["1", "2"]

                mutating func next(isolation actor: isolated (any Actor)?) async throws(EventSourceError) -> Event? {
                    remaining.isEmpty ? nil : Event(data: remaining.removeFirst())
                }

                mutating func next() async throws(EventSourceError) -> Event? {
                    try await next(isolation: nil)
                }
            }
        }
        let expected = [1, 2]
        let sut = EventSourceSequence(Events()).decoded(as: Int.self)

        var first: [Int] = []
        for try await value in sut {
            first.append(value)
        }
        var actual: [Int] = []
        for try await value in sut {
            actual.append(value)
        }

        #expect(first == expected)
        #expect(actual == expected)
    }
}

@Suite("DecodedEventSourceSequence: properties", .timeLimit(.minutes(1)))
struct DecodedEventSourceSequencePropertyTests {
    @Test("Random values encoded as JSON events decode back into the same values", .tags(.randomized))
    func roundTripsGeneratedValues() async {
        struct Reading: Codable, Hashable, Sendable {
            let name: String
            let count: Int
            let flag: Bool?
        }
        // Names may hold quotes, backslashes, newlines and characters of several bytes, which JSON
        // escapes or encodes as UTF-8 and the decoder must undo.
        let characters: [Character] = ["a", "Z", " ", "\"", "\\", "\n", "é", "👋🏽"]
        // Gen.element(of:) is nil only for an empty array, and both arrays here hold elements.
        let name = Gen.element(of: characters).map { $0! }.array(of: 0 ... 6).map { String($0) }
        let flag = Gen.element(of: [true, false]).map { $0! }.optional
        let values = zip(name, Gen.int(in: -1_000 ... 1_000), flag).array(of: 0 ... 8)
        await propertyCheck(count: 200, input: values) { fields in
            let expected = fields.map { Reading(name: $0, count: $1, flag: $2) }
            let encoder = JSONEncoder()
            let (events, continuation) = AsyncStream<Event>.makeStream()
            for reading in expected {
                continuation.yield(Event(data: String(decoding: try encoder.encode(reading), as: UTF8.self)))
            }
            continuation.finish()
            let sut = EventSourceSequence(events).decoded(as: Reading.self)

            var actual: [Reading] = []
            do throws(EventSourceError) {
                for try await reading in sut {
                    actual.append(reading)
                }
            } catch {
                Issue.record("The sequence threw \(error)")
            }

            #expect(actual == expected)
        }
    }

    @Test("Values drawn from a seed, encoded as JSON events, decode back into the same values", .tags(.randomized), arguments: 0 ..< 50 as Range<UInt64>)
    func roundTripsSeededValues(seed: UInt64) async throws {
        struct Reading: Codable, Hashable, Sendable {
            let name: String
            let count: Int
            let flag: Bool?
        }
        let characters: [Character] = ["a", "Z", " ", "\"", "\\", "\n", "é", "👋🏽"]
        var generator = Xoshiro256StarStar(seed: seed)
        var expected: [Reading] = []
        for _ in 0 ..< generator.integer(in: 0 ... 8) {
            let name = String((0 ..< generator.integer(in: 0 ... 6)).map { _ in characters[generator.integer(in: 0 ..< characters.count)] })
            let count = generator.integer(in: -1_000 ... 1_000)
            let flag = generator.bernoulli(0.25) ? nil : generator.bernoulli(0.5)
            expected.append(Reading(name: name, count: count, flag: flag))
        }
        let encoder = JSONEncoder()
        let (events, continuation) = AsyncStream<Event>.makeStream()
        for reading in expected {
            continuation.yield(Event(data: String(decoding: try encoder.encode(reading), as: UTF8.self)))
        }
        continuation.finish()
        let sut = EventSourceSequence(events).decoded(as: Reading.self)

        var actual: [Reading] = []
        for try await reading in sut {
            actual.append(reading)
        }

        #expect(actual == expected)
    }
}

#endif
