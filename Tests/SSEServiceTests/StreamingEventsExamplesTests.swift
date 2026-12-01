// The Streaming events DocC article's examples, verbatim, so the article cannot drift from the
// code. Each example's body sits unchanged between the arrangement around it (a mocked transport,
// a TestClock) and the assertions.

// Not on WASI, which doesn't build the networking modules these examples use.
#if !os(WASI)

import Afluent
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
    @Test("Reconnect: the status example refreshes its token after a 401 and waits as a 503's Retry-After asks")
    func switchesOnStatus() async throws {
        struct Tokens {
            func current() async throws -> String { "expired" }
            func refreshed() async throws -> String { "fresh" }
        }
        let url = try #require(URL(string: "https://example.com/events"))
        let tokens = Tokens()
        let clock = TestClock()
        let unauthorized = HTTPResponse(status: .unauthorized, headerFields: [.contentType: "text/event-stream"])
        let unavailable = HTTPResponse(status: .serviceUnavailable, headerFields: [.retryAfter: "45"])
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
                    } catch .clientError(.unauthorized) {
                        token = try await tokens.refreshed()
                    } catch .serverError(let error) where error == .serviceUnavailable {
                        let receivedAt = Date()
                        guard case .serviceUnavailable(let retryAfter?) = error.details(receivedAt: receivedAt) else {
                            print("The stream ended: \(error)")
                            break
                        }
                        try await clock.sleep(for: retryAfter.delay(after: receivedAt))
                    } catch {
                        print("The stream ended: \(error)")
                        break
                    }
                }
            }

            await waitUntilSleeping()
            verify(mock).send(.any, body: .any).called(.exactly(2))
            await clock.advance(by: .seconds(45))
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

    @Test("Decode: the JSON example collects each event's score in order")
    func decodesJSON() async throws {
        let url = try #require(URL(string: "https://example.com/scores"))
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: #"{"team":"red","points":3}"#))
        continuation.yield(Event(data: #"{"team":"blue","points":1}"#))
        continuation.finish()
        let eventSource = MockEventSource()
        given(eventSource).events(for: .any, body: .any).willReturn(EventSourceSequence(events))
        let expectedTeams = ["red", "blue"]
        let expectedPoints = [3, 1]

        struct Score: Decodable, Sendable {
            let team: String
            let points: Int
        }

        var scores: [Score] = []
        for try await score in eventSource.get(url).decoded(as: Score.self) {
            scores.append(score)
        }

        #expect(scores.map(\.team) == expectedTeams)
        #expect(scores.map(\.points) == expectedPoints)
    }

    @Test("Decode: the form decoder example reads name=Ada&role=admin into a member")
    func decodesForm() async throws {
        let url = try #require(URL(string: "https://example.com/members"))
        let (events, continuation) = AsyncStream<Event>.makeStream()
        continuation.yield(Event(data: "name=Ada&role=admin"))
        continuation.yield(Event(data: "role=viewer&name=Grace"))
        continuation.finish()
        let eventSource = MockEventSource()
        given(eventSource).events(for: .any, body: .any).willReturn(EventSourceSequence(events))
        let expectedNames = ["Ada", "Grace"]
        let expectedRoles = ["admin", "viewer"]

        struct FormDecoder: TopLevelDecoder, Sendable {
            struct MissingSeparator: Error {}

            func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
                var fields: [String: String] = [:]
                for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
                    guard let separator = pair.firstIndex(of: "=") else {
                        throw MissingSeparator()
                    }
                    fields[String(pair[..<separator])] = String(pair[pair.index(after: separator)...])
                }
                return try JSONDecoder().decode(type, from: JSONEncoder().encode(fields))
            }
        }

        struct Member: Decodable, Sendable {
            let name: String
            let role: String
        }

        var members: [Member] = []
        for try await member in eventSource.get(url).decoded(as: Member.self, decoder: FormDecoder()) {
            members.append(member)
        }

        #expect(members.map(\.name) == expectedNames)
        #expect(members.map(\.role) == expectedRoles)
    }
}

#endif
