// Connection isn't built for WASI: AsyncHTTPClient, swift-nio and DependencyInjection don't build
// there (NON_WASI_PACKAGES).
#if !os(WASI)

import AsyncHTTPClient
import DependencyInjection
import HTTPTypes
import Logging
import NIOCore
import NIOHTTP1

// A class, not a struct, because it owns a resource with a lifetime: AsyncHTTPClient traps in debug
// builds when a client is released without being shut down, and deinit is where the last reference
// goes. `HTTPClient.shared` would need no shutdown, but it reads with a 90-second idle timeout,
// which would end every event stream that stays quiet that long, and AsyncHTTPClient has no
// per-request read timeout to lift it.
/// The production ``HTTPTransport``, on AsyncHTTPClient.
///
/// It owns its `HTTPClient`, and so its connection pool, and shuts the client down once neither it
/// nor any body it returned is referenced. It logs to the container's `Container.eventSourceLogger`.
final class _HTTPTransport: HTTPTransport {
    private let client: HTTPClient
    // Resolved when the transport is built, in the container building it, as the transport itself
    // is resolved once per container and used from any task.
    @ConstructorInjected(Container.eventSourceLogger) fileprivate var logger: Logger

    init() {
        var configuration = HTTPClient.Configuration(
            // The fetch standard's limit, which browsers' EventSource follows. 307 and 308 keep the
            // method and body, 303 turns into a GET, as AsyncHTTPClient does by default.
            redirectConfiguration: .follow(max: 20, allowCycles: false),
            // No read timeout: an event stream may go quiet for as long as the server likes, and
            // only the caller knows how long is too long.
            timeout: .init(connect: .seconds(10), read: nil),
            // Off, so the body is the bytes the server sent, and nothing asks it to compress them.
            decompression: .disabled
        )
        // The event stream reconnects on its own schedule (the server's `retry:`), so a failed
        // connection is reported at once rather than retried here until the connect timeout.
        configuration.connectionPool.retryConnectionEstablishment = false
        configuration.networkFrameworkWaitForConnectivity = false
        client = HTTPClient(eventLoopGroup: HTTPClient.defaultEventLoopGroup, configuration: configuration)
    }

    deinit {
        // Nothing is left to wait for the result: no request can still be using the client.
        _ = client.shutdown()
    }

    func send(_ request: HTTPRequest, body: [UInt8]?) async throws(TransportError) -> StreamingResponse {
        do {
            return try await response(to: request, body: body)
        } catch {
            // Debug, not error: the event source decides whether the failure ends the stream, and
            // logs it if so. Cancellation isn't a failure.
            if error != .cancelled {
                logger.debug("Request failed", metadata: request.logMetadata.merging(["error.type": "\(error)"]) { $1 })
            }
            throw error
        }
    }

    private func response(to request: HTTPRequest, body: [UInt8]?) async throws(TransportError) -> StreamingResponse {
        let clientRequest = try HTTPClientRequest(request, body: body)
        // A caller that is already cancelled sends nothing. Without this check, AsyncHTTPClient
        // would race its own cancellation against the connection attempt, and a refused
        // connection could win.
        guard !Task.isCancelled else { throw .cancelled }
        let response: HTTPClientResponse
        do {
            // No deadline: AsyncHTTPClient's would also bound the body, which streams for as long as
            // the server keeps it open. The connect timeout bounds the wait for a connection.
            response = try await client.execute(clientRequest, deadline: .distantFuture, logger: logger.cappedForAsyncHTTPClient)
        } catch {
            // Cancellation reaches AsyncHTTPClient as whatever error it ended the request with
            // (a closed connection, say), so a cancelled task's failure is reported as cancelled.
            throw Task.isCancelled ? .cancelled : TransportError(error)
        }
        return StreamingResponse(
            head: try HTTPResponse(response),
            body: StreamingResponse.Body(Chunks(base: response.body, transport: self))
        )
    }
}

extension Logger {
    // AsyncHTTPClient logs every response part it reads at trace, the head's header values and the
    // body's bytes (event data) included, and nothing at debug or above that holds either. Through
    // the documented level setter, which a LogHandler must keep to the one Logger it is set on,
    // rather than a LogHandler wrapping the caller's that drops trace messages: that would be a
    // second handler to keep up with swift-log's protocol. A handler with a process-wide level
    // override that ignores the setter would let trace through.
    /// The logger at `debug`, or at its own level when that is higher.
    fileprivate var cappedForAsyncHTTPClient: Logger {
        guard logLevel < .debug else { return self }
        var logger = self
        logger.logLevel = .debug
        return logger
    }
}

extension HTTPClientRequest {
    fileprivate init(_ request: HTTPRequest, body: [UInt8]?) throws(TransportError) {
        guard let scheme = request.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let authority = request.authority, !authority.isEmpty
        else {
            throw .invalidRequest
        }
        self.init(url: "\(scheme)://\(authority)\(request.path ?? "/")")
        method = HTTPMethod(rawValue: request.method.rawValue)
        for field in request.headerFields {
            headers.add(name: field.name.rawName, value: field.value)
        }
        if let body {
            self.body = .bytes(body)
        }
    }
}

extension HTTPResponse {
    fileprivate init(_ response: HTTPClientResponse) throws(TransportError) {
        // HTTPResponse.Status traps outside 0...999. HTTP/1 status lines hold three digits, but an
        // HTTP/2 server's `:status` is any number it writes.
        let code = Int(response.status.code)
        guard (100...999).contains(code) else {
            throw .invalidResponse
        }
        var fields = HTTPFields()
        for (name, value) in response.headers {
            guard let fieldName = HTTPField.Name(name) else {
                throw .invalidResponse
            }
            fields.append(HTTPField(name: fieldName, value: value))
        }
        self.init(status: .init(code: code, reasonPhrase: response.status.reasonPhrase), headerFields: fields)
    }
}

/// A response body's buffers as byte chunks, one per buffer AsyncHTTPClient delivers, converted as
/// each arrives.
private struct Chunks: AsyncSequence, Sendable {
    typealias Element = [UInt8]
    typealias Failure = TransportError

    let base: HTTPClientResponse.Body
    // Keeps the client from shutting down while the body is still being read.
    let transport: _HTTPTransport

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(base: base.makeAsyncIterator(), transport: transport)
    }

    struct AsyncIterator: AsyncIteratorProtocol {
        typealias Element = [UInt8]
        typealias Failure = TransportError

        var base: HTTPClientResponse.Body.AsyncIterator
        let transport: _HTTPTransport

        mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
            do {
                guard let buffer = try await base.next(isolation: actor) else {
                    return nil
                }
                return Array(buffer.readableBytesView)
            } catch {
                let error = Task.isCancelled ? TransportError.cancelled : TransportError(error)
                // Debug, as for a send: the event source decides whether the stream ends.
                if error != .cancelled {
                    transport.logger.debug("Response body failed", metadata: ["error.type": "\(error)"])
                }
                throw error
            }
        }

        mutating func next() async throws(TransportError) -> [UInt8]? {
            try await next(isolation: nil)
        }
    }
}

#endif
