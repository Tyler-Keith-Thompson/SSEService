// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import AsyncHTTPClient
import NIOHTTP1

extension TransportError {
    // `package` rather than internal so the tests can pin the mapping of the errors a local server
    // can't produce on demand (the connect and handshake timeouts).

    /// The transport error that an error thrown by AsyncHTTPClient, or the networking stack under
    /// it, stands for.
    ///
    /// An error this doesn't recognize (a TLS failure, a refused or reset connection, a DNS
    /// failure, an HTTP/2 protocol error) means the connection failed: it is
    /// ``TransportError/connectionFailed``.
    ///
    /// - Parameter error: The error AsyncHTTPClient threw.
    package init(_ error: any Error) {
        switch error {
        case let error as TransportError:
            self = error
        case is CancellationError:
            self = .cancelled
        case let error as HTTPClientError:
            self = TransportError(clientError: error)
        // The parser's word for a connection that closed partway through a response: the response
        // wasn't malformed, it just never finished.
        case HTTPParserError.invalidEOFState:
            self = .connectionFailed
        case is HTTPParserError:
            self = .invalidResponse
        default:
            self = .connectionFailed
        }
    }

    private init(clientError error: HTTPClientError) {
        switch error {
        case .cancelled:
            self = .cancelled
        case .connectTimeout, .tlsHandshakeTimeout, .socksHandshakeTimeout, .httpProxyHandshakeTimeout,
            .getConnectionFromPoolTimeout, .readTimeout, .writeTimeout, .deadlineExceeded:
            self = .timedOut
        case .invalidURL, .emptyHost, .emptyScheme, .missingSocketPath, .traceRequestWithBody,
            .bodyLengthMismatch:
            self = .invalidRequest
        case .redirectLimitReached, .redirectCycleDetected:
            self = .tooManyRedirects
        case .invalidProxyResponse, .identityCodingIncorrectlyPresent:
            self = .invalidResponse
        default:
            self = .connectionFailed
        }
    }
}

#endif
