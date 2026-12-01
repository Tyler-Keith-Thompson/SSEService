// The `events` operator over asynchronous sequences of chunks. Each test is self-contained; see
// EventStreamParserTests.swift. No test sleeps: an AsyncStream's continuation hands the operator
// exactly the chunks a test yields, and the time limit fails a test that waits for more.

import EventStream
import PropertyBased
import SSEServiceTestSupport
import Testing

@Suite("AsyncEventSequence", .timeLimit(.minutes(1)))
struct AsyncEventSequenceTests {
    @Test("An event is delivered as soon as its chunk arrives, while the base stays open")
    func deliveredBeforeBaseFinishes() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("data: x\n\n".utf8)
        let expected = Event(data: "x")
        let sut = base.events
        var iterator = sut.makeAsyncIterator()
        continuation.yield(chunk)

        let actual = await iterator.next()

        #expect(actual == expected)
        continuation.finish()
    }

    @Test("Several events from one chunk are delivered one at a time, in order")
    func severalEventsFromOneChunk() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("data: a\n\nevent: add\ndata: b\n\ndata: c\n\n".utf8)
        let expected = [Event(data: "a"), Event(type: "add", data: "b"), Event(data: "c")]
        let sut = base.events
        var iterator = sut.makeAsyncIterator()
        continuation.yield(chunk)

        var actual: [Event] = []
        for _ in expected {
            if let event = await iterator.next() {
                actual.append(event)
            }
        }

        #expect(actual == expected)
        continuation.finish()
    }

    @Test("Events split across chunks are delivered once each is complete")
    func eventsAcrossChunks() async {
        let chunks = [Array("da".utf8), Array("ta: a\r".utf8), Array("\n\r\ndata: b\n".utf8), Array("\n".utf8)]
        let base = AsyncStream<[UInt8]> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        let expected = [Event(data: "a"), Event(data: "b")]
        let sut = base.events

        var actual: [Event] = []
        for await event in sut {
            actual.append(event)
        }

        #expect(actual == expected)
    }

    @Test("When the base ends mid-event, that event is dropped and the sequence ends")
    func baseEndingMidEventDropsIt() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("data: a\n\ndata: b\n".utf8)
        let expected = [Event(data: "a")]
        let sut = base.events
        continuation.yield(chunk)
        continuation.finish()

        var actual: [Event] = []
        for await event in sut {
            actual.append(event)
        }

        #expect(actual == expected)
    }

    @Test("An empty base gives no events")
    func emptyBase() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let expected: [Event] = []
        let sut = base.events
        continuation.finish()

        var actual: [Event] = []
        for await event in sut {
            actual.append(event)
        }

        #expect(actual == expected)
    }

    @Test("A base's error is thrown with its own type, after the events before it")
    func baseErrorPropagates() async {
        struct Disconnected: Error, Equatable {}
        // An asynchronous sequence whose Failure is a concrete type, which AsyncThrowingStream's
        // `any Error` can't show: one chunk, then Disconnected.
        struct Chunks: AsyncSequence {
            let chunk: [UInt8]

            func makeAsyncIterator() -> Iterator { Iterator(chunk: chunk) }

            struct Iterator: AsyncIteratorProtocol {
                var chunk: [UInt8]?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(Disconnected) -> [UInt8]? {
                    guard let chunk else { throw Disconnected() }
                    self.chunk = nil
                    return chunk
                }

                mutating func next() async throws(Disconnected) -> [UInt8]? {
                    try await next(isolation: nil)
                }
            }
        }
        let base = Chunks(chunk: Array("data: a\n\ndata: b\n".utf8))
        let expected = [Event(data: "a")]
        let expectedError = Disconnected()
        let sut = base.events

        var actual: [Event] = []
        var actualError: Disconnected?
        do throws(Disconnected) {
            for try await event in sut {
                actual.append(event)
            }
        } catch {
            actualError = error
        }

        #expect(actual == expected)
        #expect(actualError == expectedError)
    }

    @Test("After the base throws, every later call returns nil")
    func nilAfterError() async throws {
        struct Disconnected: Error, Equatable {}
        // A base that throws on every call, so a second call reaching it would throw again.
        struct Failing: AsyncSequence {
            func makeAsyncIterator() -> Iterator { Iterator() }

            struct Iterator: AsyncIteratorProtocol {
                mutating func next(isolation actor: isolated (any Actor)?) async throws(Disconnected) -> [UInt8]? {
                    throw Disconnected()
                }

                mutating func next() async throws(Disconnected) -> [UInt8]? {
                    try await next(isolation: nil)
                }
            }
        }
        let expectedError = Disconnected()
        var iterator = Failing().events.makeAsyncIterator()
        var firstError: Disconnected?
        do throws(Disconnected) {
            _ = try await iterator.next()
        } catch {
            firstError = error
        }

        let actual = try await iterator.next()

        #expect(firstError == expectedError)
        #expect(actual == nil)
    }

    @Test("After the base ends, a later call returns nil")
    func nilAfterEnd() async throws {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        var iterator = base.events.makeAsyncIterator()
        continuation.finish()
        _ = await iterator.next()

        let actual = await iterator.next()

        #expect(actual == nil)
    }

    @Test("Blocks with no data still set the last event ID and reconnection time, readable after the end")
    func dataLessBlocksSetIDAndRetry() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("id: 7\n\nretry: 3000\n\n".utf8)
        let expectedEvents: [Event] = []
        let expectedLastEventID = "7"
        let expectedReconnectionTime: Duration? = .seconds(3)
        var iterator = base.events.makeAsyncIterator()
        continuation.yield(chunk)
        continuation.finish()

        var actualEvents: [Event] = []
        while let event = await iterator.next() {
            actualEvents.append(event)
        }

        #expect(actualEvents == expectedEvents)
        #expect(iterator.lastEventID == expectedLastEventID)
        #expect(iterator.reconnectionTime == expectedReconnectionTime)
    }

    @Test("The last event ID and reconnection time update once their chunk is read, while the base stays open")
    func idAndRetryUpdateWhileOpen() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("data: a\n\nid: 7\nretry: 3000\n\n".utf8)
        let expectedEvent = Event(data: "a")
        let expectedLastEventID = "7"
        let expectedReconnectionTime: Duration? = .seconds(3)
        var iterator = base.events.makeAsyncIterator()
        continuation.yield(chunk)

        let actual = await iterator.next()

        #expect(actual == expectedEvent)
        #expect(iterator.lastEventID == expectedLastEventID)
        #expect(iterator.reconnectionTime == expectedReconnectionTime)
        continuation.finish()
    }

    @Test("Before any chunk is read, the last event ID is empty and the reconnection time nil")
    func idAndRetryStartUnset() {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let expectedLastEventID = ""
        let iterator = base.events.makeAsyncIterator()

        let actualLastEventID = iterator.lastEventID
        let actualReconnectionTime = iterator.reconnectionTime

        #expect(actualLastEventID == expectedLastEventID)
        #expect(actualReconnectionTime == nil)
        continuation.finish()
    }

    @Test("The sequence is Sendable when its base is")
    func sendable() {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let sut = base.events

        let actual: any Sendable = sut

        #expect(actual is AsyncEventSequence<AsyncStream<[UInt8]>>)
        continuation.finish()
    }

    @Test("A sequence started from a last event ID reports it before reading, and an event without id: carries it")
    func startsFromLastEventID() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("data: a\n\n".utf8)
        let expectedLastEventID = "X"
        let expected = Event(data: "a", id: "X")
        let sut = base.events(lastEventID: "X")
        var iterator = sut.makeAsyncIterator()
        let lastEventIDBeforeReading = iterator.lastEventID
        continuation.yield(chunk)

        let actual = await iterator.next()

        #expect(lastEventIDBeforeReading == expectedLastEventID)
        #expect(actual == expected)
        continuation.finish()
    }

    @Test("A sequence started from a last event ID still removes a leading byte order mark")
    func startsFromLastEventIDRemovesByteOrderMark() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("data: a\n\n".utf8)
        let expected = Event(data: "a", id: "X")
        let sut = base.events(lastEventID: "X")
        var iterator = sut.makeAsyncIterator()
        continuation.yield(chunk)

        let actual = await iterator.next()

        #expect(actual == expected)
        continuation.finish()
    }

    @Test("An id: field in a stream started from a last event ID replaces it")
    func idFieldReplacesStartingLastEventID() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("id: Y\ndata: a\n\n".utf8)
        let expected = Event(data: "a", id: "Y")
        let expectedLastEventID = "Y"
        let sut = base.events(lastEventID: "X")
        var iterator = sut.makeAsyncIterator()
        continuation.yield(chunk)

        let actual = await iterator.next()

        #expect(actual == expected)
        #expect(iterator.lastEventID == expectedLastEventID)
        continuation.finish()
    }

    @Test("Each event carries the starting last event ID until an id: field replaces it", .tags(.randomized))
    func startingLastEventIDCarriedUntilReplaced() async {
        let identifier = Gen.element(of: ["", "1", "X", "a b", "é"]).map { $0! }
        let block = zip(Gen.element(of: ["a", "b", ""]).map { $0! }, identifier.optional)
        await propertyCheck(count: 200, input: identifier, block.array(of: 0 ... 6)) { start, blocks in
            // The naive reference: a running ID, starting at `start`, that each id: field replaces.
            var running = start
            var expected: [Event] = []
            var stream = ""
            for (data, id) in blocks {
                if let id {
                    stream += "id: \(id)\n"
                    running = id
                }
                stream += "data: \(data)\n\n"
                expected.append(Event(data: data, id: running.isEmpty ? nil : running))
            }
            let chunk = Array(stream.utf8)
            let base = AsyncStream<[UInt8]> { continuation in
                continuation.yield(chunk)
                continuation.finish()
            }
            let sut = base.events(lastEventID: start)

            var actual: [Event] = []
            for await event in sut {
                actual.append(event)
            }

            #expect(actual == expected)
        }
    }
}
