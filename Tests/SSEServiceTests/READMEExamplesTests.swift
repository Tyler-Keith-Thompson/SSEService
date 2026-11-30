// The README's examples, verbatim, so the README cannot drift from the code. Each example's body
// sits unchanged between the arrangement around it (a mocked transport, a TestClock) and the
// assertions.

// Not on WASI, which doesn't build the networking modules these examples use.
#if !os(WASI)

import Clocks
import DependencyInjection
import Foundation
import HTTPTypes
import Logging
import Mockable
import SSEService
import Testing

@Suite("README examples", .timeLimit(.minutes(1)))
struct READMEExamplesTests {
    @Test("Usage: the example connects with a GET of its URL and iterates the stream's events")
    func usage() async throws {
        let url = try #require(URL(string: "https://example.com/events"))
        let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("event: greeting\ndata: hello\n\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))
        let clock = TestClock()
        // Returns once the event source waits on the clock to reconnect, after the body ended:
        // checkSuspension throws while a sleep is pending.
        func waitUntilSleeping() async {
            while (try? await clock.checkSuspension()) != nil {}
        }

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let task = Task {
                let eventSource = Container.eventSource()

                for try await event in eventSource.get(url) {
                    print(event.type, event.data)
                }
            }

            await waitUntilSleeping()
            task.cancel()
            try await task.value

            verify(mock)
                .send(.matching { $0.method == .get && $0.scheme == "https" && $0.authority == "example.com" && $0.path == "/events" }, body: .value(nil))
                .called(.once)
        }
    }
}

#endif
