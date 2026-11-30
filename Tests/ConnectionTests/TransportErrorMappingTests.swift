// The mapping from AsyncHTTPClient's and swift-nio's errors to TransportError. The local-server
// tests reach most cases end to end; this pins every row, including the timeouts, which a local
// server can't produce without waiting out a real clock. Each test is self-contained.

// Not on WASI, which doesn't build Connection.
#if !os(WASI)

import AsyncHTTPClient
import Connection
import NIOCore
import NIOHTTP1
import Testing

@Suite("TransportError from AsyncHTTPClient's errors")
struct TransportErrorMappingTests {
    @Test(
        "Each AsyncHTTPClient error maps to the transport error it stands for",
        arguments: [
            (HTTPClientError.cancelled, TransportError.cancelled),
            (HTTPClientError.connectTimeout, TransportError.timedOut),
            (HTTPClientError.tlsHandshakeTimeout, TransportError.timedOut),
            (HTTPClientError.socksHandshakeTimeout, TransportError.timedOut),
            (HTTPClientError.httpProxyHandshakeTimeout, TransportError.timedOut),
            (HTTPClientError.getConnectionFromPoolTimeout, TransportError.timedOut),
            (HTTPClientError.readTimeout, TransportError.timedOut),
            (HTTPClientError.writeTimeout, TransportError.timedOut),
            (HTTPClientError.deadlineExceeded, TransportError.timedOut),
            (HTTPClientError.invalidURL, TransportError.invalidRequest),
            (HTTPClientError.emptyHost, TransportError.invalidRequest),
            (HTTPClientError.emptyScheme, TransportError.invalidRequest),
            (HTTPClientError.missingSocketPath, TransportError.invalidRequest),
            (HTTPClientError.traceRequestWithBody, TransportError.invalidRequest),
            (HTTPClientError.bodyLengthMismatch, TransportError.invalidRequest),
            (HTTPClientError.redirectLimitReached, TransportError.tooManyRedirects),
            (HTTPClientError.redirectCycleDetected, TransportError.tooManyRedirects),
            (HTTPClientError.invalidProxyResponse, TransportError.invalidResponse),
            (HTTPClientError.identityCodingIncorrectlyPresent, TransportError.invalidResponse),
            (HTTPClientError.remoteConnectionClosed, TransportError.connectionFailed),
            (HTTPClientError.uncleanShutdown, TransportError.connectionFailed),
            (HTTPClientError.alreadyShutdown, TransportError.connectionFailed),
        ]
    )
    func mapsClientError(error: HTTPClientError, expected: TransportError) {
        let actual = TransportError(error)

        #expect(actual == expected)
    }

    @Test("CancellationError maps to cancelled")
    func mapsCancellationError() {
        let expected = TransportError.cancelled

        let actual = TransportError(CancellationError())

        #expect(actual == expected)
    }

    @Test("An HTTP parser error maps to invalidResponse")
    func mapsParserError() {
        let expected = TransportError.invalidResponse

        let actual = TransportError(HTTPParserError.invalidStatus)

        #expect(actual == expected)
    }

    @Test("A connection that closes partway through a response, as the parser reports it, maps to connectionFailed")
    func mapsEndOfFileMidResponse() {
        let expected = TransportError.connectionFailed

        let actual = TransportError(HTTPParserError.invalidEOFState)

        #expect(actual == expected)
    }

    @Test("A TransportError maps to itself")
    func mapsTransportError() {
        let expected = TransportError.tooManyRedirects

        let actual = TransportError(expected)

        #expect(actual == expected)
    }

    @Test("An error the mapping doesn't recognize maps to connectionFailed")
    func mapsUnknownError() {
        let expected = TransportError.connectionFailed

        let actual = TransportError(ChannelError.ioOnClosedChannel)

        #expect(actual == expected)
    }
}

#endif
