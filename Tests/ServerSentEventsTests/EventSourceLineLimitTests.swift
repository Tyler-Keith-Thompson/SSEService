// The production EventSource with a limit on line length, over a Mockable HTTPTransport and a
// TestClock registered in each test's container. Each test is self-contained. No test sleeps: bodies
// hand over exactly the chunks a test gives them, and a reconnect would wait on a clock no test
// advances, so the time limit fails a test whose stream reconnects.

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

@Suite("EventSource: line length limit", .timeLimit(.minutes(1)))
struct EventSourceLineLimitTests {
    @Test("A line past the limit ends the sequence with lineTooLong after the events before it, without reconnecting")
    func lineTooLongEndsWithoutReconnect() async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedEvents = [Event(data: "a")]
        let expected = EventSourceError.lineTooLong
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        // The long line never ends, and the body stays open, so only the limit ends the stream.
        continuation.yield(Array("data: a\n\ndata: 0123".utf8))
        continuation.yield(Array("456789".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock<Duration>()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).limitingLineLength(to: 15)

            var actualEvents: [Event] = []
            var actual: EventSourceError?
            do throws(EventSourceError) {
                for try await event in sut {
                    actualEvents.append(event)
                }
            } catch {
                actual = error
            }

            #expect(actualEvents == expectedEvents)
            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
            continuation.finish()
        }
    }

    @Test("A line exactly at the limit is read as usual")
    func lineAtLimitDelivered() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expected = [Event(data: "0123456789")]
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: 0123456789\r\n\r\n".utf8))
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock<Duration>()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource().events(for: request, body: nil).limitingLineLength(to: 16)

            var actual: [Event] = []
            for try await event in sut {
                actual.append(event)
                if actual.count == expected.count { break }
            }

            #expect(actual == expected)
            continuation.finish()
        }
    }

    @Test("A sequence of the caller's own events comes back unchanged")
    func ownEventsUnchanged() async throws {
        let expected = [Event(data: String(repeating: "x", count: 100))]
        let (events, continuation) = AsyncStream<Event>.makeStream()
        for event in expected {
            continuation.yield(event)
        }
        continuation.finish()
        let sut = EventSourceSequence(events).limitingLineLength(to: 1)

        var actual: [Event] = []
        for try await event in sut {
            actual.append(event)
        }

        #expect(actual == expected)
    }
}

#endif
