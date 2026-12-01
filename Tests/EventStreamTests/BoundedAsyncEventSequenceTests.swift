// The `events(maximumLineLength:)` operator over asynchronous sequences of chunks. Each test is
// self-contained; see EventStreamParserTests.swift. No test sleeps: an AsyncStream's continuation
// hands the operator exactly the chunks a test yields, and the time limit fails a test that waits
// for more.

import EventStream
import SSEServiceTestSupport
import Testing

@Suite("BoundedAsyncEventSequence", .timeLimit(.minutes(1)))
struct BoundedAsyncEventSequenceTests {
    @Test("The events before a line past the limit are delivered, then lineTooLong, then nil")
    func eventsThenLineTooLong() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("data: a\n\ndata: b\n\n01234567890\ndata: c\n\n".utf8)
        let expected = [Event(data: "a"), Event(data: "b")]
        let expectedError = BoundedAsyncEventSequence<AsyncStream<[UInt8]>>.Failure.lineTooLong
        var iterator = base.events(maximumLineLength: 10).makeAsyncIterator()
        continuation.yield(chunk)

        var actual: [Event] = []
        var actualError: BoundedAsyncEventSequence<AsyncStream<[UInt8]>>.Failure?
        do throws(BoundedAsyncEventSequence<AsyncStream<[UInt8]>>.Failure) {
            while let event = try await iterator.next() {
                actual.append(event)
            }
        } catch {
            actualError = error
        }
        let afterError = try? await iterator.next()

        #expect(actual == expected)
        #expect(actualError == expectedError)
        #expect(afterError == nil)
        continuation.finish()
    }

    @Test("A line that never ends, split across chunks, throws once past the limit while the base stays open")
    func unterminatedLineThrowsWhileOpen() async {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunks = [Array("data: 0123".utf8), Array("4567".utf8), Array("89".utf8)]
        let expectedError = BoundedAsyncEventSequence<AsyncStream<[UInt8]>>.Failure.lineTooLong
        var iterator = base.events(maximumLineLength: 15).makeAsyncIterator()
        for chunk in chunks {
            continuation.yield(chunk)
        }

        var actualError: BoundedAsyncEventSequence<AsyncStream<[UInt8]>>.Failure?
        do throws(BoundedAsyncEventSequence<AsyncStream<[UInt8]>>.Failure) {
            _ = try await iterator.next()
        } catch {
            actualError = error
        }

        #expect(actualError == expectedError)
        continuation.finish()
    }

    @Test("A base's error is thrown as base(_:)")
    func baseErrorWrapped() async {
        struct Disconnected: Error, Equatable {}
        let (base, continuation) = AsyncThrowingStream<[UInt8], any Error>.makeStream()
        continuation.yield(Array("data: a\n\n".utf8))
        continuation.finish(throwing: Disconnected())
        let expected = [Event(data: "a")]
        var iterator = base.events(maximumLineLength: 10).makeAsyncIterator()

        var actual: [Event] = []
        var actualError: (any Error)?
        do {
            while let event = try await iterator.next() {
                actual.append(event)
            }
        } catch {
            if case .base(let base) = error {
                actualError = base
            }
        }

        #expect(actual == expected)
        #expect(actualError is Disconnected)
    }

    @Test("Under the limit, the events, last event ID and reconnection time are those of the unbounded sequence")
    func underLimitMatchesUnbounded() async throws {
        let chunks = [Array("id: 7\nretry: 300".utf8), Array("0\ndata: a\n\nda".utf8), Array("ta: b\n\n".utf8)]
        let base = AsyncStream<[UInt8]> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        var unbounded = base.events.makeAsyncIterator()
        var expected: [Event] = []
        while let event = await unbounded.next() {
            expected.append(event)
        }
        let bounded = AsyncStream<[UInt8]> { continuation in
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
        var sut = bounded.events(maximumLineLength: 12).makeAsyncIterator()

        var actual: [Event] = []
        while let event = try await sut.next() {
            actual.append(event)
        }

        #expect(actual == expected)
        #expect(sut.lastEventID == unbounded.lastEventID)
        #expect(sut.reconnectionTime == unbounded.reconnectionTime)
    }

    @Test("A bounded sequence started from a last event ID reports it before reading, and an event without id: carries it")
    func startsFromLastEventID() async throws {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk = Array("data: a\n\n".utf8)
        let expectedLastEventID = "X"
        let expected = Event(data: "a", id: "X")
        let sut = base.events(lastEventID: "X", maximumLineLength: 64)
        var iterator = sut.makeAsyncIterator()
        let lastEventIDBeforeReading = iterator.lastEventID
        continuation.yield(chunk)

        let actual = try await iterator.next()

        #expect(lastEventIDBeforeReading == expectedLastEventID)
        #expect(actual == expected)
        continuation.finish()
    }

    @Test("A bounded sequence started from a last event ID still removes a leading byte order mark")
    func startsFromLastEventIDRemovesByteOrderMark() async throws {
        let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
        let chunk: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("data: a\n\n".utf8)
        let expected = Event(data: "a", id: "X")
        let sut = base.events(lastEventID: "X", maximumLineLength: 7)
        var iterator = sut.makeAsyncIterator()
        continuation.yield(chunk)

        let actual = try await iterator.next()

        #expect(actual == expected)
        continuation.finish()
    }
}
