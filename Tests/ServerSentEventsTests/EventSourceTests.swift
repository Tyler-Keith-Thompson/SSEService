// The production EventSource, resolved from Container.eventSource with useProduction(), over a
// Mockable HTTPTransport and a TestClock registered in each test's container. Each test is
// self-contained. No test sleeps: an AsyncStream's continuation hands the body exactly the chunks a
// test yields. Tests that read a body to its end reconnect `.never`, so the end ends the sequence;
// EventSourceReconnectionTests covers what happens otherwise.

// Not on WASI, which doesn't build ServerSentEvents.
#if !os(WASI)

import Clocks
import Connection
import DependencyInjection
import EventStream
import Foundation
import HTTPTypes
import Logging
import Mockable
import ServerSentEvents
import Synchronization
import Testing

@Suite("EventSource", .timeLimit(.minutes(1)))
struct EventSourceTests {
    @Test("A 200 text/event-stream response whose body arrives in several chunks yields its events in order")
    func yieldsEventsAcrossChunks() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let chunks: [[UInt8]] = [
            Array("data: fi".utf8),
            Array("rst\n\nevent: add\nda".utf8),
            Array("ta: second\nid: 2\n\n".utf8),
            Array("data: third\n\n".utf8),
        ]
        let expected = [Event(data: "first"), Event(type: "add", data: "second", id: "2"), Event(data: "third", id: "2")]
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        for chunk in chunks {
            continuation.yield(chunk)
        }
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actual: [Event] = []
            for try await event in sut.events(for: request, body: nil).reconnecting(with: .never) {
                actual.append(event)
            }

            #expect(actual == expected)
        }
    }

    @Test("An event is delivered as soon as its blank line arrives, while the connection stays open")
    func deliversBeforeBodyEnds() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = Event(data: "x")
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()
            var iterator = sut.events(for: request, body: nil).makeAsyncIterator()
            continuation.yield(Array("data: x\n\n".utf8))

            let actual = try await iterator.next()

            #expect(actual == expected)
            continuation.finish()
        }
    }

    @Test("A status other than 200 throws unexpectedStatus with that status, reads no event and doesn't reconnect", arguments: [201, 204, 301, 404, 500])
    func rejectsStatus(code: Int) async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .init(code: code), headerFields: [.contentType: "text/event-stream"])
        let expected = EventSourceError.unexpectedStatus(.init(code: code))
        let expectedEvents: [Event] = []
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: x\n\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actualEvents: [Event] = []
            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await event in sut.events(for: request, body: nil) {
                    actualEvents.append(event)
                }
            } catch {
                actual = error
            }

            #expect(actual == expected)
            #expect(actualEvents == expectedEvents)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test(
        "A 401, 404 or 503 throws unexpectedStatus holding that status, sends once and waits for no reconnect",
        arguments: [HTTPResponse.Status.unauthorized, .notFound, .serviceUnavailable]
    )
    func unexpectedStatusHoldsStatus(status: HTTPResponse.Status) async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: status, headerFields: [.contentType: "text/event-stream"])
        let expected = EventSourceError.unexpectedStatus(status)
        let clock = TestClock<Duration>()
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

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
            verify(mock).send(.any, body: .any).called(.once)
            // Throws while a sleep is pending, so this passes only when no reconnect waits.
            try await clock.checkSuspension()
        }
    }

    @Test(
        "A content type whose media type isn't text/event-stream throws unexpectedContentType and doesn't reconnect",
        arguments: ["text/html", "text/plain; charset=utf-8", "text/event-streams", "application/json; profile=text/event-stream", ""]
    )
    func rejectsContentType(contentType: String) async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: contentType])
        let expected = EventSourceError.unexpectedContentType
        let expectedEvents: [Event] = []
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: x\n\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actualEvents: [Event] = []
            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await event in sut.events(for: request, body: nil) {
                    actualEvents.append(event)
                }
            } catch {
                actual = error
            }

            #expect(actual == expected)
            #expect(actualEvents == expectedEvents)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("A response with no Content-Type throws unexpectedContentType")
    func rejectsMissingContentType() async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok)
        let expected = EventSourceError.unexpectedContentType
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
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
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test(
        "A text/event-stream content type is accepted in any case and with parameters",
        arguments: ["text/event-stream", "text/event-stream; charset=utf-8", "Text/Event-Stream", "TEXT/EVENT-STREAM;charset=UTF-8", "text/event-stream ; q=1"]
    )
    func acceptsContentType(contentType: String) async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: contentType])
        let expected = [Event(data: "x")]
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: x\n\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actual: [Event] = []
            for try await event in sut.events(for: request, body: nil).reconnecting(with: .never) {
                actual.append(event)
            }

            #expect(actual == expected)
        }
    }

    @Test("The request is sent with Accept: text/event-stream and Cache-Control: no-cache, keeping its other fields")
    func setsEventStreamHeaderFields() async throws {
        let request = HTTPRequest(
            method: .get, scheme: "https", authority: "example.com", path: "/events",
            headerFields: [.accept: "application/json", .cacheControl: "max-age=60", .authorization: "Bearer token"]
        )
        let expectedAccept = ["text/event-stream"]
        let expectedCacheControl = ["no-cache"]
        let expectedAuthorization = "Bearer token"
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        func asksForEventStream(_ sent: HTTPRequest) -> Bool {
            sent.method == request.method && sent.scheme == request.scheme && sent.authority == request.authority
                && sent.path == request.path
                && sent.headerFields[values: .accept] == expectedAccept
                && sent.headerFields[values: .cacheControl] == expectedCacheControl
                && sent.headerFields[.authorization] == expectedAuthorization
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            for try await _ in sut.events(for: request, body: nil).reconnecting(with: .never) {}

            verify(mock).send(.matching(asksForEventStream), body: .value(nil)).called(.once)
        }
    }

    @Test("A POST sends its body to the transport as given")
    func postSendsBody() async throws {
        let url = try #require(URL(string: "https://example.com/events"))
        let expectedBody: [UInt8] = Array("{\"since\":1}".utf8)
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        func isPost(_ sent: HTTPRequest) -> Bool {
            sent.method == .post && sent.headerFields[.accept] == "text/event-stream"
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            for try await _ in sut.post(url, body: expectedBody).reconnecting(with: .never) {}

            verify(mock).send(.matching(isPost), body: .value(expectedBody)).called(.once)
        }
    }

    @Test(
        "Each method shortcut sends its method, the URL, the header fields and the body",
        arguments: [HTTPRequest.Method.get, .post, .put, .patch, .delete]
    )
    func shortcutSendsMethod(method: HTTPRequest.Method) async throws {
        let url = try #require(URL(string: "https://example.com:8443/events?topic=a"))
        let headerFields: HTTPFields = [.authorization: "Bearer token"]
        let expectedBody: [UInt8] = Array("x".utf8)
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        func shortcut(of sut: any EventSource) -> EventSourceSequence? {
            switch method {
            case .get: sut.get(url, headerFields: headerFields, body: expectedBody)
            case .post: sut.post(url, headerFields: headerFields, body: expectedBody)
            case .put: sut.put(url, headerFields: headerFields, body: expectedBody)
            case .patch: sut.patch(url, headerFields: headerFields, body: expectedBody)
            case .delete: sut.delete(url, headerFields: headerFields, body: expectedBody)
            default: nil
            }
        }
        func isExpected(_ sent: HTTPRequest) -> Bool {
            sent.method == method && sent.scheme == "https" && sent.authority == "example.com:8443"
                && sent.path == "/events?topic=a" && sent.headerFields[.authorization] == "Bearer token"
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = try #require(shortcut(of: Container.eventSource())).reconnecting(with: .never)

            for try await _ in sut {}

            verify(mock).send(.matching(isExpected), body: .value(expectedBody)).called(.once)
        }
    }

    @Test(
        "Each method shortcut given a URL without a scheme throws invalidRequest at the first next and sends nothing",
        arguments: [HTTPRequest.Method.get, .post, .put, .patch, .delete]
    )
    func shortcutRejectsSchemelessURL(method: HTTPRequest.Method) async throws {
        let url = try #require(URL(string: "events"))
        let expected = EventSourceError.invalidRequest
        let mock = MockHTTPTransport()
        func shortcut(of sut: any EventSource) -> EventSourceSequence? {
            switch method {
            case .get: sut.get(url)
            case .post: sut.post(url)
            case .put: sut.put(url)
            case .patch: sut.patch(url)
            case .delete: sut.delete(url)
            default: nil
            }
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            var iterator = try #require(shortcut(of: Container.eventSource())).makeAsyncIterator()

            var actual: EventSourceError?
            do throws(EventSourceError) {
                _ = try await iterator.next()
            } catch {
                actual = error
            }

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.never)
        }
    }

    @Test("A shortcut given a URL without a scheme still takes modifyingRequest and reconnecting, and throws invalidRequest without running the modifier")
    func schemelessShortcutComposes() async throws {
        let url = try #require(URL(string: "events"))
        // Counts the modifier's calls, behind a Mutex because the modifier is @Sendable.
        final class Calls: Sendable {
            private let count = Mutex(0)

            var value: Int { count.withLock { $0 } }

            func record() {
                count.withLock { $0 += 1 }
            }
        }
        let expected = EventSourceError.invalidRequest
        let expectedCalls = 0
        let mock = MockHTTPTransport()
        let calls = Calls()

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().get(url)
                .modifyingRequest { request in
                    calls.record()
                    return request
                }
                .reconnecting(with: .exponentialBackoff())

            var actual: EventSourceError?
            var events: [Event] = []
            do throws(EventSourceError) {
                for try await event in sut {
                    events.append(event)
                }
            } catch {
                actual = error
            }

            let actualCalls = calls.value
            #expect(actual == expected)
            #expect(events.isEmpty)
            #expect(actualCalls == expectedCalls)
            verify(mock).send(.any, body: .any).called(.never)
        }
    }

    @Test("A shortcut given a relative URL whose base has a scheme sends the resolved URL")
    func relativeURLWithBaseIsResolved() async throws {
        let base = try #require(URL(string: "https://example.com/api/"))
        let url = try #require(URL(string: "events?topic=a", relativeTo: base))
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        func isResolved(_ sent: HTTPRequest) -> Bool {
            sent.scheme == "https" && sent.authority == "example.com" && sent.path == "/api/events?topic=a"
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().get(url).reconnecting(with: .never)

            for try await _ in sut {}

            verify(mock).send(.matching(isResolved), body: .any).called(.once)
        }
    }

    @Test("A shortcut given a URL without a scheme throws invalidRequest once, then ends")
    func schemelessShortcutEndsAfterError() async throws {
        let url = try #require(URL(string: "events"))
        let mock = MockHTTPTransport()

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            var iterator = Container.eventSource().get(url).makeAsyncIterator()
            _ = try? await iterator.next()

            let actual = try await iterator.next()

            #expect(actual == nil)
        }
    }

    @Test("Nothing is sent until the sequence is iterated")
    func lazyUntilIterated() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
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
            var iterator = sut.makeAsyncIterator()

            verify(mock).send(.any, body: .any).called(.never)

            _ = try await iterator.next()

            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("Each iteration of the sequence sends the request again")
    func eachIterationSends() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "x")]
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willProduce { _, _ in
            let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
            continuation.yield(Array("data: x\n\n".utf8))
            continuation.finish()
            return StreamingResponse(head: head, body: .init(body))
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).reconnecting(with: .never)

            var first: [Event] = []
            for try await event in sut {
                first.append(event)
            }
            var second: [Event] = []
            for try await event in sut {
                second.append(event)
            }

            #expect(first == expected)
            #expect(second == expected)
            verify(mock).send(.any, body: .any).called(.exactly(2))
        }
    }

    @Test("Reconnecting never, a body that ends cleanly ends the sequence, discarding the event it cut off")
    func cleanEndEndsSequence() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "a")]
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: a\n\ndata: cut off\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()
            var iterator = sut.events(for: request, body: nil).reconnecting(with: .never).makeAsyncIterator()

            var actual: [Event] = []
            while let event = try await iterator.next() {
                actual.append(event)
            }
            let afterEnd = try await iterator.next()

            #expect(actual == expected)
            #expect(afterEnd == nil)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test(
        "Reconnecting never, a transport that fails to send surfaces as the matching EventSourceError",
        arguments: zip(
            [TransportError.connectionFailed, .timedOut, .invalidRequest, .tooManyRedirects, .invalidResponse],
            [EventSourceError.connectionFailed, .timedOut, .invalidRequest, .tooManyRedirects, .invalidResponse]
        )
    )
    func sendFailureSurfaces(failure: TransportError, expected: EventSourceError) async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willThrow(failure)

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil).reconnecting(with: .never) {}
            } catch {
                actual = error
            }

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("Reconnecting never, a body that fails partway delivers the events before it, then throws the matching EventSourceError")
    func bodyFailureSurfaces() async {
        // A body whose Failure is TransportError, which AsyncThrowingStream's `any Error` can't
        // show: one chunk, then timedOut.
        struct Chunks: AsyncSequence, Sendable {
            let chunk: [UInt8]

            func makeAsyncIterator() -> Iterator { Iterator(chunk: chunk) }

            struct Iterator: AsyncIteratorProtocol {
                var chunk: [UInt8]?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
                    guard let chunk else { throw .timedOut }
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
        let body = StreamingResponse.Body(Chunks(chunk: Array("data: a\n\ndata: cut off\n".utf8)))
        let expectedEvents = [Event(data: "a")]
        let expected = EventSourceError.timedOut
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: body))

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actualEvents: [Event] = []
            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await event in sut.events(for: request, body: nil).reconnecting(with: .never) {
                    actualEvents.append(event)
                }
            } catch {
                actual = error
            }

            #expect(actualEvents == expectedEvents)
            #expect(actual == expected)
        }
    }

    @Test("A send the transport reports as cancelled once the task is cancelled ends the sequence without an error, and nothing more is sent")
    func cancelledSendEnds() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let clock = TestClock<Duration>()
        let mock = MockHTTPTransport()
        // The caller's cancellation arrives while the send waits for the response: the stub runs in
        // the iterating task, cancels it, and reports the send cancelled, as the transport does.
        given(mock).send(.any, body: .any).willProduce { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            throw TransportError.cancelled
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

            let actual = try await task.value
            try await clock.checkSuspension()

            #expect(actual == nil)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("A body the transport reports as cancelled once the task is cancelled ends the sequence after the events before it, without an error, and nothing more is sent")
    func cancelledBodyEnds() async throws {
        // A body whose Failure is TransportError: one chunk, then the caller's cancellation arrives
        // while the read waits. The iterator runs in the iterating task, cancels it, and reports
        // the read cancelled, as the transport does.
        struct Chunks: AsyncSequence, Sendable {
            let chunk: [UInt8]

            func makeAsyncIterator() -> Iterator { Iterator(chunk: chunk) }

            struct Iterator: AsyncIteratorProtocol {
                var chunk: [UInt8]?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
                    guard let chunk else {
                        withUnsafeCurrentTask { $0?.cancel() }
                        throw .cancelled
                    }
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
        let body = StreamingResponse.Body(Chunks(chunk: Array("data: a\n\n".utf8)))
        let expected = [Event(data: "a")]
        let clock = TestClock<Duration>()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: body))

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

            let actual = try await task.value
            try await clock.checkSuspension()

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }

    @Test("A sequence first iterated in a cancelled task sends nothing and ends without an error")
    func cancelledBeforeConnecting() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        // The task waits here until the test has cancelled it, so its first `next()` runs cancelled.
        let (gate, openGate) = AsyncStream<Void>.makeStream()

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil)
            let task = Task {
                for await _ in gate {}
                var iterator = sut.makeAsyncIterator()
                return try await iterator.next()
            }
            task.cancel()
            openGate.finish()

            let actual = try await task.value

            #expect(actual == nil)
            verify(mock).send(.any, body: .any).called(.never)
        }
    }

    @Test("Cancelling a task waiting for the next chunk ends the sequence without an error")
    func cancelledWhileWaitingForChunk() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        // The body stays open after its one event, so the second `next()` waits on it.
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: first\n\n".utf8))
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        // The task reports here once it has the first event, so the test cancels it during, or just
        // before, the second `next()`; either way that `next()` runs cancelled.
        let (received, report) = AsyncStream<Event>.makeStream()
        let expectedFirst = Event(data: "first")

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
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

            #expect(actualFirst == expectedFirst)
            #expect(actual == nil)
            continuation.finish()
        }
    }
}

#endif
