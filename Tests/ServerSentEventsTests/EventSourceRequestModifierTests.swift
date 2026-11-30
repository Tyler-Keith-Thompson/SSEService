// The production EventSource running request modifiers before each send, over a Mockable
// HTTPTransport and a TestClock registered in each test's container. Each test is self-contained.
// No test sleeps: each send is reported on an AsyncStream the test awaits, the test waits until the
// event source is asleep on the clock before advancing it, and bodies hand over exactly the chunks
// a test gives them.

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
import Synchronization
import Testing

@Suite("EventSource: request modifiers", .timeLimit(.minutes(1)))
struct EventSourceRequestModifierTests {
    @Test("A modifier's header is on the first request and again on the reconnect")
    func headerOnEveryConnect() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let token = try #require(HTTPField.Name("X-Token"))
        let expectedTokens: [String?] = ["secret", "secret"]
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
            let sut = Container.eventSource().events(for: request, body: nil).modifyingRequest { request in
                var request = request
                request.headerFields[token] = "secret"
                return request
            }
            let task = Task {
                var actual: [Event] = []
                for try await event in sut {
                    actual.append(event)
                    if actual.count == 2 { break }
                }
                return actual
            }
            var requests = sends.makeAsyncIterator()
            var actualTokens: [String?] = []
            actualTokens.append(await requests.next()?.headerFields[token])
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            actualTokens.append(await requests.next()?.headerFields[token])

            let actual = try await task.value

            #expect(actualTokens == expectedTokens)
            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
            secondContinuation.finish()
        }
    }

    @Test("A modifier that fetches a new token per call sends the new token on the reconnect")
    func freshTokenOnReconnect() async throws {
        // Hands out "token-1", "token-2", ... one per call, behind a Mutex because the modifier
        // that calls it is @Sendable.
        final class Tokens: Sendable {
            private let issued = Mutex(0)

            func next() -> String {
                let count = issued.withLock { issued in
                    issued += 1
                    return issued
                }
                return "token-\(count)"
            }
        }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedAuthorizations: [String?] = ["Bearer token-1", "Bearer token-2"]
        let tokens = Tokens()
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
            let sut = Container.eventSource().events(for: request, body: nil).modifyingRequest { request in
                var request = request
                request.headerFields[.authorization] = "Bearer \(tokens.next())"
                return request
            }
            let task = Task {
                var count = 0
                for try await _ in sut {
                    count += 1
                    if count == 2 { break }
                }
            }
            var requests = sends.makeAsyncIterator()
            var actual: [String?] = []
            actual.append(await requests.next()?.headerFields[.authorization])
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            actual.append(await requests.next()?.headerFields[.authorization])
            try await task.value

            #expect(actual == expectedAuthorizations)
            secondContinuation.finish()
        }
    }

    @Test("A modifier that throws ends the sequence with requestModificationFailed, and nothing is sent")
    func throwingModifierSendsNothing() async throws {
        struct TokenExpired: Error {}
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expected = EventSourceError.requestModificationFailed
        let clock = TestClock<Duration>()
        let mock = MockHTTPTransport()

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).modifyingRequest { _ in
                throw TokenExpired()
            }

            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await _ in sut {}
            } catch {
                actual = error
            }

            #expect(actual == expected)
            try await clock.checkSuspension()
            verify(mock).send(.any, body: .any).called(.never)
        }
    }

    @Test("A modifier that throws on the reconnect ends the sequence with requestModificationFailed after the first stream's events, and only the first request is sent")
    func throwingModifierOnReconnect() async throws {
        struct TokenExpired: Error {}
        // Counts the modifier's calls, behind a Mutex because the modifier is @Sendable.
        final class Calls: Sendable {
            private let count = Mutex(0)

            func next() -> Int {
                count.withLock { count in
                    count += 1
                    return count
                }
            }
        }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedEvents = [Event(data: "a")]
        let expected = EventSourceError.requestModificationFailed
        let calls = Calls()
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (body, bodyContinuation) = AsyncStream<[UInt8]>.makeStream()
        bodyContinuation.yield(Array("data: a\n\n".utf8))
        bodyContinuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willProduce { request, _ in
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
            let sut = Container.eventSource().events(for: request, body: nil).modifyingRequest { request in
                guard calls.next() == 1 else { throw TokenExpired() }
                return request
            }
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
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("Modifiers run in the order they were added: the second sees the first's change")
    func modifiersRunInOrder() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let steps = try #require(HTTPField.Name("X-Steps"))
        let expected: String? = "first, second"
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (body, bodyContinuation) = AsyncStream<[UInt8]>.makeStream()
        bodyContinuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willProduce { request, _ in
            sent.yield(request)
            return StreamingResponse(head: head, body: .init(body))
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil)
                .reconnecting(with: .never)
                .modifyingRequest { request in
                    var request = request
                    request.headerFields[steps] = "first"
                    return request
                }
                .modifyingRequest { request in
                    var request = request
                    request.headerFields[steps] = (request.headerFields[steps] ?? "") + ", second"
                    return request
                }

            for try await _ in sut {}
            var requests = sends.makeAsyncIterator()
            let actual = await requests.next()?.headerFields[steps]

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("A modifier sees the event source's Accept, Cache-Control and the reconnect's Last-Event-ID, and what it sets replaces them")
    func modifierSeesAndOverridesEventSourceFields() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let lastEventID = try #require(HTTPField.Name("Last-Event-ID"))
        let seen = try #require(HTTPField.Name("X-Seen"))
        let expectedSeen: [String?] = ["text/event-stream no-cache none", "text/event-stream no-cache 7"]
        let expectedAccept: [String?] = ["application/json", "application/json"]
        let clock = TestClock<Duration>()
        let (sends, sent) = AsyncStream<HTTPRequest>.makeStream()
        let (first, firstContinuation) = AsyncStream<[UInt8]>.makeStream()
        firstContinuation.yield(Array("id: 7\ndata: a\n\n".utf8))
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
            // Copies what it sees into X-Seen, so the sent request shows it, then replaces Accept.
            let sut = Container.eventSource().events(for: request, body: nil).modifyingRequest { request in
                var request = request
                let accept = request.headerFields[.accept] ?? "none"
                let cacheControl = request.headerFields[.cacheControl] ?? "none"
                let id = request.headerFields[lastEventID] ?? "none"
                request.headerFields[seen] = "\(accept) \(cacheControl) \(id)"
                request.headerFields[.accept] = "application/json"
                return request
            }
            let task = Task {
                var count = 0
                for try await _ in sut {
                    count += 1
                    if count == 2 { break }
                }
            }
            var requests = sends.makeAsyncIterator()
            let firstRequest = await requests.next()
            await waitUntilSleeping()
            await clock.advance(by: .seconds(3))
            let secondRequest = await requests.next()
            try await task.value

            #expect([firstRequest?.headerFields[seen], secondRequest?.headerFields[seen]] == expectedSeen)
            #expect([firstRequest?.headerFields[.accept], secondRequest?.headerFields[.accept]] == expectedAccept)
            secondContinuation.finish()
        }
    }

    @Test("A modifier on a MockEventSource stub's sequence leaves its events as they were")
    func stubPassesThrough() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expected = [Event(data: "a"), Event(type: "add", data: "b", id: "1")]
        let (events, continuation) = AsyncStream<Event>.makeStream()
        for event in expected {
            continuation.yield(event)
        }
        continuation.finish()
        let sut = MockEventSource()
        given(sut).events(for: .any, body: .any).willReturn(EventSourceSequence(events))

        var actual: [Event] = []
        for try await event in sut.events(for: request, body: nil).modifyingRequest({ $0 }) {
            actual.append(event)
        }

        #expect(actual == expected)
    }

    @Test("A modifier that throws CancellationError in a task that isn't cancelled ends the sequence with requestModificationFailed, and nothing is sent")
    func strayCancellationErrorFails() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expected = EventSourceError.requestModificationFailed
        let clock = TestClock<Duration>()
        let mock = MockHTTPTransport()

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).modifyingRequest { _ in
                throw CancellationError()
            }

            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await _ in sut {}
            } catch {
                actual = error
            }

            #expect(actual == expected)
            try await clock.checkSuspension()
            verify(mock).send(.any, body: .any).called(.never)
        }
    }

    @Test("A modifier that throws its own error once the task is cancelled ends the sequence without an error, and nothing is sent")
    func errorAfterCancellationEndsQuietly() async throws {
        struct Aborted: Error {}
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expected: [Event] = []
        let clock = TestClock<Duration>()
        let (started, start) = AsyncStream<Void>.makeStream()
        // Never yields: iterating it returns only once the modifier's task is cancelled.
        let (gate, gateContinuation) = AsyncStream<Void>.makeStream()
        let mock = MockHTTPTransport()

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).modifyingRequest { _ in
                start.yield()
                for await _ in gate {}
                throw Aborted()
            }
            let task = Task {
                var actual: [Event] = []
                for try await event in sut {
                    actual.append(event)
                }
                return actual
            }
            var starts = started.makeAsyncIterator()
            _ = await starts.next()
            task.cancel()

            let actual = try await task.value

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.never)
            gateContinuation.finish()
        }
    }
}

#endif
