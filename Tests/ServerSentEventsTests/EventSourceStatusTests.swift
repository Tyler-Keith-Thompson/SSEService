// What a caller sees when the response's status is a 4xx or a 5xx: the production EventSource,
// resolved from Container.eventSource with useProduction(), over a Mockable HTTPTransport and a
// TestClock registered in each test's container. HTTPErrors' types come through ServerSentEvents'
// re-export, as a caller's do. Each test is self-contained, and none sleeps.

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
import Testing

@Suite("EventSource status errors", .timeLimit(.minutes(1)))
struct EventSourceStatusTests {
    @Test(
        "A 4xx throws clientError holding that status, reads no event, sends once and waits for no reconnect",
        arguments: [400, 401, 403, 404, 429, 499]
    )
    func clientErrorHoldsStatus(code: Int) async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .init(code: code), headerFields: [.contentType: "text/event-stream"])
        let expected = HTTPResponse.Status(code: code)
        let expectedEvents: [Event] = []
        let clock = TestClock<Duration>()
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: x\n\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actualEvents: [Event] = []
            var actual: HTTPResponse.Status?
            do throws(EventSourceError) {
                for try await event in sut.events(for: request, body: nil) {
                    actualEvents.append(event)
                }
            } catch .clientError(let error) {
                actual = error.status
            } catch {}

            #expect(actual == expected)
            #expect(actualEvents == expectedEvents)
            verify(mock).send(.any, body: .any).called(.once)
            // Throws while a sleep is pending, so this passes only when no reconnect waits.
            try await clock.checkSuspension()
        }
    }

    @Test(
        "A 5xx throws serverError holding that status, reads no event, sends once and waits for no reconnect",
        arguments: [500, 502, 503, 504, 599]
    )
    func serverErrorHoldsStatus(code: Int) async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .init(code: code), headerFields: [.contentType: "text/event-stream"])
        let expected = HTTPResponse.Status(code: code)
        let expectedEvents: [Event] = []
        let clock = TestClock<Duration>()
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array("data: x\n\n".utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        try await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(clock) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actualEvents: [Event] = []
            var actual: HTTPResponse.Status?
            do throws(EventSourceError) {
                for try await event in sut.events(for: request, body: nil) {
                    actualEvents.append(event)
                }
            } catch .serverError(let error) {
                actual = error.status
            } catch {}

            #expect(actual == expected)
            #expect(actualEvents == expectedEvents)
            verify(mock).send(.any, body: .any).called(.once)
            // Throws while a sleep is pending, so this passes only when no reconnect waits.
            try await clock.checkSuspension()
        }
    }

    @Test("A 401 matches clientError(.unauthorized), and its details hold the WWW-Authenticate challenge")
    func unauthorizedDetailsHoldChallenge() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .unauthorized, headerFields: [.wwwAuthenticate: #"Bearer realm="events""#])
        let receivedAt = Date(timeIntervalSince1970: 1_796_083_200)
        let expected = HTTPClientError.Details.unauthorized(
            WWWAuthenticate([try Challenge(scheme: "Bearer", parameters: [try AuthenticationParameter(name: "realm", value: "events")])])
        )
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

            var actual: HTTPClientError.Details?
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil) {}
            } catch .clientError(let error) where error == .unauthorized {
                actual = error.details(receivedAt: receivedAt)
            } catch {}

            #expect(actual == expected)
        }
    }

    @Test("A 404 matches clientError(.notFound)")
    func notFoundMatchesConstant() async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .notFound, headerFields: [.contentType: "text/html"])
        let expected = true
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

            var actual = false
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil) {}
            } catch .clientError(.notFound) {
                actual = true
            } catch {}

            #expect(actual == expected)
        }
    }

    @Test("A 429 with Retry-After: 120 has details tooManyRequests(.delaySeconds(120))")
    func tooManyRequestsDetailsHoldDelay() async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .tooManyRequests, headerFields: [.retryAfter: "120"])
        let receivedAt = Date(timeIntervalSince1970: 1_796_083_200)
        let expected = HTTPClientError.Details.tooManyRequests(.delaySeconds(120))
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

            var actual: HTTPClientError.Details?
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil) {}
            } catch .clientError(let error) where error == .tooManyRequests {
                actual = error.details(receivedAt: receivedAt)
            } catch {}

            #expect(actual == expected)
        }
    }

    @Test("A 503 with a Retry-After date matches serverError(.serviceUnavailable), and its details hold that date")
    func serviceUnavailableDetailsHoldDate() async {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let head = HTTPResponse(status: .serviceUnavailable, headerFields: [.retryAfter: "Sun, 06 Nov 1994 08:49:37 GMT"])
        let receivedAt = Date(timeIntervalSince1970: 784_111_700)
        let expected = HTTPServerError.Details.serviceUnavailable(.httpDate(Date(timeIntervalSince1970: 784_111_777)))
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

            var actual: HTTPServerError.Details?
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil) {}
            } catch .serverError(let error) where error == .serviceUnavailable {
                actual = error.details(receivedAt: receivedAt)
            } catch {}

            #expect(actual == expected)
        }
    }

    @Test("A 4xx's error keeps only the fields details reads, and of the request only its method, scheme, host, port and path")
    func clientErrorCarriesNoSecrets() async throws {
        let request = HTTPRequest(
            method: .post,
            scheme: "https",
            authority: "user:password@example.com:8443",
            path: "/events?access_token=secret#top",
            headerFields: [.authorization: "Bearer secret"]
        )
        let head = HTTPResponse(
            status: .unauthorized,
            headerFields: [
                .contentType: "application/json",
                .setCookie: "session=secret",
                .wwwAuthenticate: "Bearer",
                .wwwAuthenticate: #"Basic realm="events""#,
            ]
        )
        let expectedResponse = HTTPResponse(status: .unauthorized, headerFields: [.wwwAuthenticate: "Bearer", .wwwAuthenticate: #"Basic realm="events""#])
        let expectedRequest = HTTPRequest(method: .post, scheme: "https", authority: "example.com:8443", path: "/events")
        let expectedURL = try #require(URL(string: "https://example.com:8443/events"))
        let expectedData = Data()
        let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.yield(Array(#"{"token":"secret"}"#.utf8))
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

        await withTestContainer {
            Container.eventSourceTransport.register { mock }
            Container.eventSourceClock.register { AnyClock(TestClock()) }
            Container.eventSource.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSource()

            var actual: HTTPClientError?
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil) {}
            } catch .clientError(let error) {
                actual = error
            } catch {}

            #expect(actual?.response == expectedResponse)
            #expect(actual?.request == expectedRequest)
            #expect(actual?.url == expectedURL)
            #expect(actual?.data == expectedData)
        }
    }

    @Test("A 5xx's error keeps only the fields details reads, and none of the request's header fields")
    func serverErrorCarriesNoSecrets() async throws {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events", headerFields: [.authorization: "Bearer secret"])
        let head = HTTPResponse(
            status: .serviceUnavailable,
            headerFields: [.contentType: "text/event-stream", .setCookie: "session=secret", .retryAfter: "5"]
        )
        let expectedResponse = HTTPResponse(status: .serviceUnavailable, headerFields: [.retryAfter: "5"])
        let expectedRequest = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expectedURL = try #require(URL(string: "https://example.com/events"))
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

            var actual: HTTPServerError?
            do throws(EventSourceError) {
                for try await _ in sut.events(for: request, body: nil) {}
            } catch .serverError(let error) {
                actual = error
            } catch {}

            #expect(actual?.response == expectedResponse)
            #expect(actual?.request == expectedRequest)
            #expect(actual?.url == expectedURL)
        }
    }

    @Test(
        "A 401 answering a request without a scheme, an authority or a path still throws clientError(.unauthorized)",
        arguments: [
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: "/events"),
            HTTPRequest(method: .get, scheme: nil, authority: nil, path: nil),
            HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: nil),
            HTTPRequest(method: .connect, scheme: nil, authority: "example.com:443", path: nil),
        ]
    )
    func unauthorizedForPartialRequest(request: HTTPRequest) async {
        let head = HTTPResponse(status: .unauthorized, headerFields: [.contentType: "text/event-stream"])
        let expected = EventSourceError.clientError(.unauthorized)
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
        }
    }
}

#endif
