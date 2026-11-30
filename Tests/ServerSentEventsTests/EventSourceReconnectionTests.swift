// The production EventSource reconnecting, over a Mockable HTTPTransport and a TestClock registered
// in each test's container. Each test is self-contained. No test sleeps: each send is reported on an
// AsyncStream the test awaits, the test waits until the event source is asleep on the clock before
// advancing it, and bodies hand over exactly the chunks a test gives them.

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

@Suite("EventSource: reconnection", .timeLimit(.minutes(1)))
struct EventSourceReconnectionTests {
    @Test(
        "After a body that ends, or fails in a way that may pass, the reconnect sends the last event ID in Last-Event-ID and its events follow",
        arguments: [nil, TransportError.connectionFailed, .timedOut, .invalidResponse]
    )
    func reconnectsWithLastEventID(failure: TransportError?) async throws {
        // A first body that delivers one chunk, then ends, or throws `failure`.
        struct FirstBody: AsyncSequence, Sendable {
            let chunk: [UInt8]
            let failure: TransportError?

            func makeAsyncIterator() -> Iterator { Iterator(chunk: chunk, failure: failure) }

            struct Iterator: AsyncIteratorProtocol {
                var chunk: [UInt8]?
                let failure: TransportError?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
                    if let chunk {
                        self.chunk = nil
                        return chunk
                    }
                    if let failure { throw failure }
                    return nil
                }

                mutating func next() async throws(TransportError) -> [UInt8]? {
                    try await next(isolation: nil)
                }
            }
        }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let lastEventID = try #require(HTTPField.Name("Last-Event-ID"))
        let expectedFirstLastEventID: String? = nil
        let expectedLastEventID: String? = "7"
        let expected = [Event(data: "a", id: "7"), Event(data: "b", id: "8")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("id: 8\ndata: b\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(FirstBody(chunk: Array("id: 7\ndata: a\n\n".utf8), failure: failure)))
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
            let firstRequest = await requests.next()
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            let secondRequest = await requests.next()

            let actual = try await task.value

            #expect(firstRequest?.headerFields[lastEventID] == expectedFirstLastEventID)
            #expect(secondRequest?.headerFields[lastEventID] == expectedLastEventID)
            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
            secondContinuation.finish()
        }
    }

    @Test("After retry: 5000, nothing is sent until 5 seconds have passed, and one request then")
    func waitsServerRetry() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "a", retry: .milliseconds(5000)), Event(data: "b")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (first, firstContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstContinuation.yield(Array("retry: 5000\ndata: a\n\n".utf8))
        firstContinuation.finish()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: b\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(first))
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

            await clock.advance(by: .milliseconds(4999))

            verify(mock).send(.any, body: .any).called(.once)

            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()
            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
            secondContinuation.finish()
        }
    }

    @Test("Without a retry: field, the reconnect waits 3 seconds")
    func waitsDefaultInterval() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "a"), Event(data: "b")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (first, firstContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstContinuation.yield(Array("data: a\n\n".utf8))
        firstContinuation.finish()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: b\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(first))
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

    @Test(
        "A reconnect whose response isn't a 200 event stream ends the sequence with its error, and nothing more is sent",
        arguments: zip(
            [HTTPResponse(status: .noContent, headerFields: [.contentType: "text/event-stream"]), HTTPResponse(status: .internalServerError, headerFields: [.contentType: "text/event-stream"]), HTTPResponse(status: .ok, headerFields: [.contentType: "text/html"])],
            [EventSourceError.unexpectedStatus(.noContent), .unexpectedStatus(.internalServerError), .unexpectedContentType]
        )
    )
    func reconnectRejected(rejection: HTTPResponse, expected: EventSourceError) async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedEvents = [Event(data: "a")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (first, firstContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstContinuation.yield(Array("data: a\n\n".utf8))
        firstContinuation.finish()
        let (rejected, rejectedContinuation) = AsyncStream<[UInt8]>.makeStream()
        rejectedContinuation.yield(Array("data: never read\n\n".utf8))
        rejectedContinuation.finish()
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(first))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: rejection, body: .init(rejected))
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
            let task = Task { () -> ([Event], EventSourceError?) in
                var actualEvents: [Event] = []
                do throws(EventSourceError) {
                    for try await event in sut {
                        actualEvents.append(event)
                    }
                } catch {
                    return (actualEvents, error)
                }
                return (actualEvents, nil)
            }
            var requests = sends.makeAsyncIterator()
            _ = await requests.next()
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))

            let (actualEvents, actual) = await task.value

            #expect(actualEvents == expectedEvents)
            #expect(actual == expected)
            try await clock.checkSuspension()
            verify(mock).send(.any, body: .any).called(.exactly(2))
        }
    }

    @Test(
        "A send that fails in a way that may pass is tried again after the interval",
        arguments: [TransportError.connectionFailed, .timedOut, .invalidResponse]
    )
    func failedSendReconnects(failure: TransportError) async throws {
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
                throw failure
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

    @Test(
        "A request that can't be sent throws at once, without waiting or sending again",
        arguments: zip([TransportError.invalidRequest, .tooManyRedirects], [EventSourceError.invalidRequest, .tooManyRedirects])
    )
    func failedSendIsTerminal(failure: TransportError, expected: EventSourceError) async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let clock = TestClock<Duration>()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willThrow(failure)

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil) {}
            } catch {
                actual = error
            }

            #expect(actual == expected)
            try await clock.checkSuspension()
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("Cancelling the task while it waits to reconnect ends the sequence without an error, and nothing more is sent")
    func cancelledWhileWaiting() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "a")]
        let clock = TestClock<Duration>()
        let (body, bodyContinuation) = AsyncStream<[UInt8]>.makeStream()
        bodyContinuation.yield(Array("data: a\n\n".utf8))
        bodyContinuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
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
                }
                return actual
            }
            await waitUntilSleeping()
            task.cancel()

            let actual = try await task.value
            await clock.advance(by: .seconds(60))

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("exponentialBackoff doubles the wait after each failed attempt, and starts over once a stream opens")
    func backoffGrowsAndResets() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "a"), Event(data: "b")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (opened, openedContinuation) = AsyncStream<[UInt8]>.makeStream()
        openedContinuation.yield(Array("data: a\n\n".utf8))
        openedContinuation.finish()
        let (last, lastContinuation) = AsyncStream<[UInt8]>.makeStream()
        lastContinuation.yield(Array("data: b\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                throw TransportError.connectionFailed
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                throw TransportError.connectionFailed
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(opened))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(last))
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
                .reconnecting(with: .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30)))
            let task = Task {
                var actual: [Event] = []
                for try await event in sut {
                    actual.append(event)
                    if actual.count == 2 { break }
                }
                return actual
            }
            var requests = sends.makeAsyncIterator()

            // The first connect fails: 1 s before the first attempt.
            _ = await requests.next()
            await waitUntilSleeping()
            await clock.advance(by: .milliseconds(999))
            verify(mock).send(.any, body: .any).called(.once)
            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()

            // That attempt fails too: 2 s before the second.
            await waitUntilSleeping()
            await clock.advance(by: .milliseconds(1999))
            verify(mock).send(.any, body: .any).called(.exactly(2))
            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()

            // The second opens, and its body ends: 1 s again, not 4.
            await waitUntilSleeping()
            await clock.advance(by: .milliseconds(999))
            verify(mock).send(.any, body: .any).called(.exactly(3))
            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()

            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(4))
            lastContinuation.finish()
        }
    }

    @Test("A 200 event stream whose body ends empty doesn't start the backoff over, and one that delivers a chunk does")
    func backoffResetsOnBodyNotHead() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "a"), Event(data: "b")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (firstEmpty, firstEmptyContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstEmptyContinuation.finish()
        let (secondEmpty, secondEmptyContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondEmptyContinuation.finish()
        let (delivering, deliveringContinuation) = AsyncStream<[UInt8]>.makeStream()
        deliveringContinuation.yield(Array("data: a\n\n".utf8))
        deliveringContinuation.finish()
        let (last, lastContinuation) = AsyncStream<[UInt8]>.makeStream()
        lastContinuation.yield(Array("data: b\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(firstEmpty))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(secondEmpty))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(delivering))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(last))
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
                .reconnecting(with: .exponentialBackoff(initialDelay: .seconds(1), maxDelay: .seconds(30)))
            let task = Task {
                var actual: [Event] = []
                for try await event in sut {
                    actual.append(event)
                    if actual.count == 2 { break }
                }
                return actual
            }
            var requests = sends.makeAsyncIterator()

            // The first 200's body ends empty: 1 s before the first attempt.
            _ = await requests.next()
            await waitUntilSleeping()
            await clock.advance(by: .milliseconds(999))
            verify(mock).send(.any, body: .any).called(.once)
            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()

            // The second 200's body ends empty too: 2 s, not 1.
            await waitUntilSleeping()
            await clock.advance(by: .milliseconds(1999))
            verify(mock).send(.any, body: .any).called(.exactly(2))
            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()

            // The third delivers a chunk, then ends: 1 s again, not 4.
            await waitUntilSleeping()
            await clock.advance(by: .milliseconds(999))
            verify(mock).send(.any, body: .any).called(.exactly(3))
            await clock.advance(by: .milliseconds(1))
            _ = await requests.next()

            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(4))
            lastContinuation.finish()
        }
    }

    @Test("A reconnect after a stream whose last event had no id: still sends the ID an earlier stream set")
    func keepsLastEventIDAcrossStreams() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let lastEventID = try #require(HTTPField.Name("Last-Event-ID"))
        let expectedLastEventIDs: [String?] = [nil, "7", "7"]
        let expected = [Event(data: "a", id: "7"), Event(data: "b", id: "7"), Event(data: "c", id: "7")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (first, firstContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstContinuation.yield(Array("id: 7\ndata: a\n\n".utf8))
        firstContinuation.finish()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: b\n\n".utf8))
        secondContinuation.finish()
        let (third, thirdContinuation) = AsyncStream<[UInt8]>.makeStream()
        thirdContinuation.yield(Array("data: c\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(first))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(second))
            }
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(third))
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
                    if actual.count == 3 { break }
                }
                return actual
            }
            var requests = sends.makeAsyncIterator()
            var actualLastEventIDs: [String?] = []
            actualLastEventIDs.append(await requests.next()?.headerFields[lastEventID])
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            actualLastEventIDs.append(await requests.next()?.headerFields[lastEventID])
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            actualLastEventIDs.append(await requests.next()?.headerFields[lastEventID])

            let actual = try await task.value

            #expect(actualLastEventIDs == expectedLastEventIDs)
            #expect(actual == expected)
            thirdContinuation.finish()
        }
    }

    @Test("A Last-Event-ID the request carries is sent again on reconnect until the server sets another ID")
    func keepsCallerLastEventID() async throws {
        let lastEventID = try #require(HTTPField.Name("Last-Event-ID"))
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events", headerFields: [lastEventID: "3"])
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedLastEventIDs: [String?] = ["3", "3"]
        let expected = [Event(data: "a", id: "3"), Event(data: "b", id: "3")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (first, firstContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstContinuation.yield(Array("data: a\n\n".utf8))
        firstContinuation.finish()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: b\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(first))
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
            var actualLastEventIDs: [String?] = []
            actualLastEventIDs.append(await requests.next()?.headerFields[lastEventID])
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            actualLastEventIDs.append(await requests.next()?.headerFields[lastEventID])

            let actual = try await task.value

            #expect(actualLastEventIDs == expectedLastEventIDs)
            #expect(actual == expected)
            secondContinuation.finish()
        }
    }

    @Test("An empty id: from the server stops the reconnect sending Last-Event-ID")
    func emptyIDClearsLastEventID() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let lastEventID = try #require(HTTPField.Name("Last-Event-ID"))
        let expected = [Event(data: "a", id: "7"), Event(data: "b"), Event(data: "c")]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (first, firstContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstContinuation.yield(Array("id: 7\ndata: a\n\nid\ndata: b\n\n".utf8))
        firstContinuation.finish()
        let (second, secondContinuation) = AsyncStream<[UInt8]>.makeStream()
        secondContinuation.yield(Array("data: c\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willProduce { request, _ in
                sent.yield(request)
                return StreamingResponse(head: head, body: .init(first))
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
                    if actual.count == 3 { break }
                }
                return actual
            }
            var requests = sends.makeAsyncIterator()
            _ = await requests.next()
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            let secondRequest = await requests.next()

            let actual = try await task.value

            #expect(secondRequest?.headerFields[lastEventID] == nil)
            #expect(actual == expected)
            secondContinuation.finish()
        }
    }
}

#endif
