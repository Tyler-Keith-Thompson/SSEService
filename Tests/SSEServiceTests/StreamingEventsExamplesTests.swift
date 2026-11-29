// The Streaming events DocC article's examples, verbatim, so the article cannot drift from the
// code. Each example's body sits unchanged between the arrangement around it (a mocked transport,
// a TestClock) and the assertions.

import Clocks
import DependencyInjection
import Foundation
import HTTPTypes
import Logging
import Mockable
import SSEService
import Testing

@Suite("Streaming events examples", .timeLimit(.minutes(1)))
struct StreamingEventsExamplesTests {
    @Test("Reconnect: the status example refreshes its token after a 401 and waits 30 seconds after a 503")
    func switchesOnStatus() async throws {
        struct Tokens {
            func current() async throws -> String { "expired" }
            func refreshed() async throws -> String { "fresh" }
        }
        let url = try #require(URL(string: "https://example.com/events"))
        let tokens = Tokens()
        let clock = TestClock()
        let unauthorized = HTTPResponse(status: .unauthorized, headerFields: [.contentType: "text/event-stream"])
        let unavailable = HTTPResponse(status: .serviceUnavailable, headerFields: [.contentType: "text/event-stream"])
        let ok = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let (empty, emptyContinuation) = AsyncStream<[UInt8]>.makeStream()
        emptyContinuation.finish()
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: hello\n\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock)
            .send(.any, body: .any).willReturn(StreamingResponse(head: unauthorized, body: .init(empty)))
            .send(.any, body: .any).willReturn(StreamingResponse(head: unavailable, body: .init(empty)))
            .send(.any, body: .any).willReturn(StreamingResponse(head: ok, body: .init(body)))
        // Returns once the example waits on the clock: checkSuspension throws while a sleep is
        // pending.
        func waitUntilSleeping() async {
            while (try? await clock.checkSuspension()) != nil {}
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let eventSource = Container.eventSource()
            let task = Task {
                var token = try await tokens.current()
                while true {
                    do throws(EventSourceError) {
                        for try await event in eventSource.get(url, headerFields: [.authorization: "Bearer \(token)"]) {
                            print(event.data)
                        }
                        break
                    } catch .unexpectedStatus(.unauthorized) {
                        token = try await tokens.refreshed()
                    } catch .unexpectedStatus(.serviceUnavailable) {
                        try await clock.sleep(for: .seconds(30))
                    } catch {
                        print("The stream ended: \(error)")
                        break
                    }
                }
            }

            await waitUntilSleeping()
            verify(mock).send(.any, body: .any).called(.exactly(2))
            await clock.advance(by: .seconds(30))
            // The third stream's body ends, so its event source waits to reconnect.
            await waitUntilSleeping()
            task.cancel()
            try await task.value

            verify(mock)
                .send(.matching { $0.headerFields[.authorization] == "Bearer expired" }, body: .any)
                .called(.once)
            verify(mock)
                .send(.matching { $0.headerFields[.authorization] == "Bearer fresh" }, body: .any)
                .called(.exactly(2))
        }
    }
}
