// The transport seam: a Mockable double of HTTPTransport, registered on a factory inside a test
// container and called through the protocol. Each test is self-contained and declares its own
// factory; Connection's own `Container` factory arrives with its production conformer.

import Connection
import DependencyInjection
import HTTPTypes
import Mockable
import Testing

@Suite("HTTPTransport", .timeLimit(.minutes(1)))
struct HTTPTransportTests {
    @Test("A transport resolved from a test container returns the stubbed head and body chunks")
    func resolvesStubbedResponse() async throws {
        let httpTransport = Factory { MockHTTPTransport() as HTTPTransport }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expectedHead = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedChunks: [[UInt8]] = [Array("data: a\n".utf8), Array("\n".utf8)]
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        for chunk in expectedChunks {
            continuation.yield(chunk)
        }
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: expectedHead, body: .init(chunks)))

        try await withTestContainer {
            httpTransport.register { mock }
            let sut = httpTransport()

            let actual = try await sut.send(request, body: nil)

            var actualChunks: [[UInt8]] = []
            for try await chunk in actual.body {
                actualChunks.append(chunk)
            }
            #expect(actual.head == expectedHead)
            #expect(actualChunks == expectedChunks)
            verify(mock).send(.value(request), body: .value(nil)).called(.once)
        }
    }

    @Test("The request's body reaches the transport as given")
    func passesRequestBody() async throws {
        let httpTransport = Factory { MockHTTPTransport() as HTTPTransport }
        let request = HTTPRequest(method: .post, scheme: "https", authority: "example.com", path: "/events")
        let expectedBody: [UInt8] = Array("{\"since\":1}".utf8)
        let head = HTTPResponse(status: .ok)
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(chunks)))

        try await withTestContainer {
            httpTransport.register { mock }
            let sut = httpTransport()

            _ = try await sut.send(request, body: expectedBody)

            verify(mock).send(.value(request), body: .value(expectedBody)).called(.once)
        }
    }

    @Test("A transport that can't connect throws connectionFailed to its caller")
    func connectionFailedReachesCaller() async {
        let httpTransport = Factory { MockHTTPTransport() as HTTPTransport }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let expected = TransportError.connectionFailed
        let mock = MockHTTPTransport()
        given(mock).send(.any, body: .any).willThrow(expected)

        await withTestContainer {
            httpTransport.register { mock }
            let sut = httpTransport()

            var actual: TransportError?
            do throws(TransportError) {
                _ = try await sut.send(request, body: nil)
            } catch {
                actual = error
            }

            #expect(actual == expected)
            verify(mock).send(.any, body: .any).called(.once)
        }
    }
}
