// What a caller of the production EventSource sees for each failure the transport seam can
// produce, over a Mockable HTTPTransport and a TestClock registered in each test's container.
// Each test is self-contained. No test sleeps: each send is reported on an AsyncStream the test
// awaits, the test waits until the event source is asleep on the clock before advancing it, and
// bodies hand over exactly the chunks a test gives them. Failures other suites already pin
// (a refused send, a body that times out or isn't valid HTTP, a cancel while waiting to
// reconnect) aren't repeated here.

// Not on WASI, which doesn't build ServerSentEvents.
#if !os(WASI)

import Clocks
import Connection
import DependencyInjection
import EventStream
import HTTPTypes
import Logging
import Mockable
import ServerSentEvents
import Testing

@Suite("EventSource: transport failures", .timeLimit(.minutes(1)))
struct EventSourceTransportFailureTests {
    @Test("A connection reset partway through an event discards it, reconnects after the wait, and only the new connection's events arrive")
    func resetMidEventDiscardsPartialEvent() async throws {
        // A first body that delivers an event's data line with no blank line after it, then fails
        // with connectionFailed.
        struct ResetBody: AsyncSequence, Sendable {
            let chunk: [UInt8]

            func makeAsyncIterator() -> Iterator { Iterator(chunk: chunk) }

            struct Iterator: AsyncIteratorProtocol {
                var chunk: [UInt8]?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
                    guard let chunk else { throw .connectionFailed }
                    self.chunk = nil
                    return chunk
                }

                mutating func next() async throws(TransportError) -> [UInt8]? {
                    try await next(isolation: nil)
                }
            }
        }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "b"), Event(data: "c")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: b\n\n".utf8))
        secondContinuation.yield(Array("data: c\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(ResetBody(chunk: Array("data: partial\n".utf8))))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(second))
            }
        // Returns once the event source waits on the clock: checkSuspension throws while a sleep is
        // pending.
        func waitUntilSleeping() async {
            while (try? await clock.checkSuspension()) != nil {}
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil)
            let task = Task {
                var actual: [Event] = []
                for try await event in sut {
                    actual.append(event)
                    if actual.count == 2 { break }
                }
                return actual
            }
            var requests = sends.makeAsyncIterator()
            _ = await requests.next()
            await waitUntilSleeping()

            await clock.advance(by: .milliseconds(2999))

            verify(mock).send(.any, body: .any).called(.once)

            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()
            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
            secondContinuation.finish()
        }
    }

    @Test("Invalid UTF-8 in a data line arrives as U+FFFD, one per maximal invalid subsequence, and the stream goes on")
    func invalidUTF8IsReplaced() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        // 0xFF and 0xFE are never UTF-8, so each is its own replacement. 0xE2 0x82 starts a
        // three-byte character the line feed cuts short, so the two are one.
        let invalid: [UInt8] = Array("data: a".utf8) + [0xFF, 0xFE] + Array("b\n\n".utf8)
        let truncated: [UInt8] = Array("data: c".utf8) + [0xE2, 0x82] + Array("\n\n".utf8)
        let valid = Array("data: d\n\n".utf8)
        let expected = [Event(data: "a\u{FFFD}\u{FFFD}b"), Event(data: "c\u{FFFD}"), Event(data: "d")]
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(invalid)
        continuation.yield(truncated)
        continuation.yield(valid)
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).reconnecting(with: .never)

            var actual: [Event] = []
            for try await event in sut {
                actual.append(event)
            }

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("A 200 event stream whose body ends before any event reconnects after the wait")
    func emptyBodyReconnects() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = Event(data: "a")
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (empty, emptyContinuation) = AsyncStream<[UInt8]>.makeStream()
        emptyContinuation.finish()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: a\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(empty))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(second))
            }
        func waitUntilSleeping() async {
            while (try? await clock.checkSuspension()) != nil {}
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil)
            let task = Task {
                var iterator = sut.makeAsyncIterator()
                return try await iterator.next()
            }
            var requests = sends.makeAsyncIterator()
            _ = await requests.next()
            await waitUntilSleeping()

            await clock.advance(by: .milliseconds(2999))

            verify(mock).send(.any, body: .any).called(.once)

            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()
            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
            secondContinuation.finish()
        }
    }

    @Test("Reconnecting never, a 200 event stream whose body ends before any event ends the sequence with no events and no error")
    func emptyBodyNeverEndsCleanly() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected: [Event] = []
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).reconnecting(with: .never)

            var actual: [Event] = []
            for try await event in sut {
                actual.append(event)
            }

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("Cancelling a task waiting for the next chunk sends nothing more, even once the reconnection time has passed")
    func cancelWhileReadingDoesNotReconnect() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedFirst = Event(data: "first")
        let clock = TestClock<Duration>()
        // The body stays open after its one event, so the second `next()` waits on it.
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: first\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        // The task reports here once it has the first event, so the test cancels it during, or just
        // before, the second `next()`; either way that `next()` runs cancelled.
        let (received, report) = AsyncStream<Event>.makeStream()

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil)
            let task = Task {
                var iterator = sut.makeAsyncIterator()
                if let first = try await iterator.next() {
                    report.yield(first)
                }
                return try await iterator.next()
            }
            var reports = received.makeAsyncIterator()
            let actualFirst = await reports.next()
            task.cancel()

            let actual = try await task.value
            await clock.advance(by: .seconds(60))

            #expect(actualFirst == expectedFirst)
            #expect(actual == nil)
            try await clock.checkSuspension()
            verify(mock).send(.any, body: .any).called(.once)
            continuation.finish()
        }
    }

    @Test("A send the transport reports as cancelled while the task isn't cancelled is a dropped connection: it is tried again after the wait")
    func strayCancelledSendReconnects() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = Event(data: "a")
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (body, bodyContinuation) = AsyncStream<[UInt8]>.makeStream()
        bodyContinuation.yield(Array("data: a\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                throw TransportError.cancelled
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(body))
            }
        func waitUntilSleeping() async {
            while (try? await clock.checkSuspension()) != nil {}
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil)
            let task = Task {
                var iterator = sut.makeAsyncIterator()
                return try await iterator.next()
            }
            var requests = sends.makeAsyncIterator()
            _ = await requests.next()
            await waitUntilSleeping()

            await clock.advance(by: .milliseconds(2999))

            verify(mock).send(.any, body: .any).called(.once)

            await clock.advance(by: .milliseconds(1))
            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
            bodyContinuation.finish()
        }
    }

    @Test("A body the transport reports as cancelled while the task isn't cancelled is a dropped connection: the events before it arrive, then the reconnect's")
    func strayCancelledBodyReconnects() async throws {
        // A first body that delivers one chunk, then fails with cancelled.
        struct CancelledBody: AsyncSequence, Sendable {
            let chunk: [UInt8]

            func makeAsyncIterator() -> Iterator { Iterator(chunk: chunk) }

            struct Iterator: AsyncIteratorProtocol {
                var chunk: [UInt8]?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
                    guard let chunk else { throw .cancelled }
                    self.chunk = nil
                    return chunk
                }

                mutating func next() async throws(TransportError) -> [UInt8]? {
                    try await next(isolation: nil)
                }
            }
        }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "a"), Event(data: "b")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: b\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(CancelledBody(chunk: Array("data: a\n\n".utf8))))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(second))
            }
        func waitUntilSleeping() async {
            while (try? await clock.checkSuspension()) != nil {}
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil)
            let task = Task {
                var actual: [Event] = []
                for try await event in sut {
                    actual.append(event)
                    if actual.count == 2 { break }
                }
                return actual
            }
            var requests = sends.makeAsyncIterator()
            _ = await requests.next()
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            _ = await requests.next()

            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
            secondContinuation.finish()
        }
    }

    @Test("Reconnecting never, a send the transport reports as cancelled while the task isn't cancelled throws connectionFailed")
    func strayCancelledSendNeverThrowsConnectionFailed() async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expected = EventSourceError.connectionFailed
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willThrow(TransportError.cancelled)

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).reconnecting(with: .never)

            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await _ in sut {}
            } catch {
                actual = error
            }

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }
}

#endif
