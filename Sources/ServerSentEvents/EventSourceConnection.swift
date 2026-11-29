import Connection
import EventStream
import Foundation
import HTTPTypes

/// The events of one request's response, read from the transport as an event source reads its
/// connection: the request is sent at the first `next()`, the response is checked, and its body's
/// chunks go through an ``EventStreamParser`` as they arrive.
struct EventSourceConnection: AsyncSequence, Sendable {
    typealias Element = Event
    typealias Failure = EventSourceError

    let transport: any HTTPTransport
    /// The request as sent, with the event stream's `Accept` and `Cache-Control` fields.
    let request: HTTPRequest
    let body: [UInt8]?

    init(transport: any HTTPTransport, request: HTTPRequest, body: [UInt8]?) {
        self.transport = transport
        self.request = request.askingForEventStream
        self.body = body
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(connection: self)
    }

    struct AsyncIterator: AsyncIteratorProtocol {
        typealias Element = Event
        typealias Failure = EventSourceError

        /// Where the connection is: not yet sent, reading the body, or done.
        private enum State {
            case connecting
            case open(StreamingResponse.Body.AsyncIterator)
            case closed
        }

        private let connection: EventSourceConnection
        private var state = State.connecting
        // The parser lives in the iterator rather than per response, so the last event ID and the
        // reconnection time it holds can outlast one connection.
        private var parser = EventStreamParser()
        /// The events of the last chunk not yet returned. One chunk can complete several events,
        /// and each `next()` returns one.
        private var pending = [Event]().makeIterator()

        fileprivate init(connection: EventSourceConnection) {
            self.connection = connection
        }

        mutating func next(isolation actor: isolated (any Actor)?) async throws(EventSourceError) -> Event? {
            while true {
                if let event = pending.next() {
                    return event
                }
                switch state {
                case .closed:
                    return nil
                case .connecting:
                    let body: StreamingResponse.Body.AsyncIterator?
                    do throws(EventSourceError) {
                        body = try await connection.open()
                    } catch {
                        close()
                        throw error
                    }
                    guard let body else {
                        close()
                        return nil
                    }
                    state = .open(body)
                case .open(var body):
                    let chunk: [UInt8]?
                    do throws(TransportError) {
                        chunk = try await body.next(isolation: actor)
                    } catch {
                        try close(after: error)
                        return nil
                    }
                    guard let chunk else {
                        close()
                        return nil
                    }
                    state = .open(body)
                    pending = parser.parse(chunk).makeIterator()
                }
            }
        }

        mutating func next() async throws(EventSourceError) -> Event? {
            try await next(isolation: nil)
        }

        /// Ends the stream: nothing more is read, and the event in progress is discarded.
        private mutating func close() {
            state = .closed
            parser.finish()
        }

        /// Ends the stream after a transport failure, throwing its ``EventSourceError``, or nothing
        /// when the failure is cancellation.
        private mutating func close(after error: TransportError) throws(EventSourceError) {
            close()
            if let error = EventSourceError(error) {
                throw error
            }
        }
    }
}

extension EventSourceConnection {
    /// Sends the request and returns the body of a response that is an event stream, or `nil`
    /// when the task is cancelled first.
    ///
    /// - Throws: ``EventSourceError/unexpectedStatus`` or
    ///   ``EventSourceError/unexpectedContentType`` for a response that isn't one, and the
    ///   transport's failure otherwise.
    fileprivate func open() async throws(EventSourceError) -> StreamingResponse.Body.AsyncIterator? {
        guard !Task.isCancelled else {
            return nil
        }
        let response: StreamingResponse
        do throws(TransportError) {
            response = try await transport.send(request, body: body)
        } catch {
            guard let error = EventSourceError(error) else {
                return nil
            }
            throw error
        }
        guard response.head.status == .ok else {
            throw .unexpectedStatus
        }
        guard response.head.isEventStream else {
            throw .unexpectedContentType
        }
        return response.body.makeAsyncIterator()
    }
}

extension HTTPRequest {
    /// The request with the header fields an event source sends: `Accept: text/event-stream` and
    /// `Cache-Control: no-cache`, in place of any values the caller gave them.
    fileprivate var askingForEventStream: HTTPRequest {
        var request = self
        request.headerFields[.accept] = "text/event-stream"
        request.headerFields[.cacheControl] = "no-cache"
        return request
    }
}

extension HTTPResponse {
    /// Whether the response's `Content-Type` names the media type `text/event-stream`, in any case
    /// and with any parameters, such as `; charset=utf-8`.
    fileprivate var isEventStream: Bool {
        guard let contentType = headerFields[.contentType] else {
            return false
        }
        let mediaType = contentType.prefix { $0 != ";" }.trimmingCharacters(in: .whitespaces)
        return mediaType.lowercased() == "text/event-stream"
    }
}

extension EventSourceError {
    /// The event source error a transport error stands for, or `nil` for cancellation, which ends
    /// the stream without one.
    fileprivate init?(_ error: TransportError) {
        switch error {
        case .connectionFailed: self = .connectionFailed
        case .timedOut: self = .timedOut
        case .invalidRequest: self = .invalidRequest
        case .tooManyRedirects: self = .tooManyRedirects
        case .invalidResponse: self = .invalidResponse
        case .cancelled: return nil
        }
    }
}
