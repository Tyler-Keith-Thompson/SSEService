// EventSourceSequence over events a caller supplies, as a MockEventSource stub returns them. Each
// test is self-contained. No test sleeps: an AsyncStream's continuation hands the sequence exactly
// the events a test yields.

// Not on WASI, which doesn't build ServerSentEvents.
#if !os(WASI)

import DependencyInjection
import EventStream
import Foundation
import HTTPTypes
import Mockable
import ServerSentEvents
import Testing

/// A small consumer of the event source, as an app's feature would be: it resolves the event source
/// from its factory and collects the headlines a feed streams.
private struct NewsFeed {
    @Injected(Container.eventSource) var eventSource: EventSource

    func headlines(from url: URL) async throws(EventSourceError) -> [String] {
        var headlines: [String] = []
        for try await event in eventSource.get(url) where event.type == "headline" {
            headlines.append(event.data)
        }
        return headlines
    }
}

@Suite("EventSourceSequence", .timeLimit(.minutes(1)))
struct EventSourceSequenceTests {
    @Test("A MockEventSource stubbed with an AsyncStream's events delivers them in order, then ends")
    func mockDeliversStubbedEvents() async throws {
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
        for try await event in sut.events(for: request, body: nil) {
            actual.append(event)
        }

        #expect(actual == expected)
        verify(sut).events(for: .value(request), body: .value(nil)).called(.once)
    }

    @Test("A MockEventSource registered on Container.eventSource replaces the event source in a consumer, whose get reaches the mock with a GET of the URL")
    func mockReplacesEventSourceInConsumer() async throws {
        let url = try #require(URL(string: "https://example.com/news"))
        let expected = ["Markets rally", "Rain tomorrow"]
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(type: "headline", data: expected[0]))
        continuation.yield(Event(type: "ping", data: ""))
        continuation.yield(Event(type: "headline", data: expected[1]))
        continuation.finish()
        let mock = MockEventSource()
        given(mock).events(for: .any, body: .any).willReturn(EventSourceSequence(events))
        func isGet(_ sent: HTTPRequest) -> Bool {
            sent.method == .get && sent.scheme == "https" && sent.authority == "example.com" && sent.path == "/news"
        }

        try await withTestContainer {
            Container.eventSource.register { mock }
            let sut = NewsFeed()

            let actual = try await sut.headlines(from: url)

            #expect(actual == expected)
            verify(mock).events(for: .matching(isGet), body: .value(nil)).called(.once)
        }
    }

    @Test("An empty base ends the sequence without an event")
    func emptyBase() async throws {
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.finish()
        let expected: [Event] = []
        let sut = EventSourceSequence(events)

        var actual: [Event] = []
        for try await event in sut {
            actual.append(event)
        }

        #expect(actual == expected)
    }

    @Test("A base's EventSourceError is thrown with its type, after the events before it")
    func baseErrorSurfaces() async {
        // A base whose Failure is EventSourceError, which AsyncThrowingStream's `any Error` can't
        // show: one event, then unexpectedStatus.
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
        let expected = [Event(data: "a")]
        let expectedError = EventSourceError.unexpectedStatus(.badGateway)
        let sut = EventSourceSequence(Events(event: expected[0]))

        var actual: [Event] = []
        var actualError: EventSourceError?
        do throws(EventSourceError) {
            for try await event in sut {
                actual.append(event)
            }
        } catch {
            actualError = error
        }

        #expect(actual == expected)
        #expect(actualError == expectedError)
    }

    @Test("reconnecting(with:) leaves a sequence of a caller's own events as it was")
    func reconnectingKeepsCallerEvents() async throws {
        let expected = [Event(data: "a"), Event(data: "b")]
        let (events, continuation) = AsyncStream<Event>.makeStream()
        for event in expected {
            continuation.yield(event)
        }
        continuation.finish()
        let sut = EventSourceSequence(events).reconnecting(with: .exponentialBackoff())

        var actual: [Event] = []
        for try await event in sut {
            actual.append(event)
        }

        #expect(actual == expected)
    }
}

#endif
