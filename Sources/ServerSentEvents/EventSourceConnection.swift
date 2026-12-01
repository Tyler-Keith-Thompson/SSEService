// ServerSentEvents isn't built for WASI: it sits on Connection and DependencyInjection, which
// don't build there.
#if !os(WASI)

import Clocks
import Connection
import EventStream
import Foundation
import HTTPTypes
import Logging

/// The events of one request's responses, read from the transport as an event source reads its
/// connection: the request is sent at the first `next()`, the response is checked, and its body's
/// chunks go through an ``EventStreamParser`` as they arrive. When the body ends or the connection
/// drops, it waits as its ``ReconnectionStrategy`` says and sends the request again, with the last
/// event ID in `Last-Event-ID`. Before every send, its request modifiers run in turn on that
/// request. It logs each connect and reconnect, each stream that opens, and the failure that ends
/// it, to its logger.
struct EventSourceConnection: AsyncSequence, Sendable {
    typealias Element = Event
    typealias Failure = EventSourceError

    let transport: any HTTPTransport
    /// The clock the waits between connections run on.
    let clock: AnyClock<Duration>
    /// Where the connection's lifecycle is logged.
    let logger: Logger
    /// The request as given, with the event stream's `Accept` and `Cache-Control` fields.
    let request: HTTPRequest
    let body: [UInt8]?
    let strategy: any ReconnectionStrategy
    /// What runs on the request before each send, in order, each given the one before's result.
    let requestModifiers: [@Sendable (HTTPRequest) async throws -> HTTPRequest]
    /// The most bytes a line of the stream may hold, or `nil` for no limit.
    let maximumLineLength: Int?

    init(
        transport: any HTTPTransport,
        clock: AnyClock<Duration>,
        logger: Logger,
        request: HTTPRequest,
        body: [UInt8]?,
        strategy: any ReconnectionStrategy = .reconnectionTime,
        requestModifiers: [@Sendable (HTTPRequest) async throws -> HTTPRequest] = [],
        maximumLineLength: Int? = nil
    ) {
        self.transport = transport
        self.clock = clock
        self.logger = logger
        self.request = request.askingForEventStream
        self.body = body
        self.strategy = strategy
        self.requestModifiers = requestModifiers
        self.maximumLineLength = maximumLineLength
    }

    /// The same connection, reconnecting as another strategy says.
    func reconnecting(with strategy: some ReconnectionStrategy) -> EventSourceConnection {
        EventSourceConnection(transport: transport, clock: clock, logger: logger, request: request, body: body, strategy: strategy, requestModifiers: requestModifiers, maximumLineLength: maximumLineLength)
    }

    /// The same connection, with one more modifier run on the request before each send, after the
    /// ones it already has.
    func modifyingRequest(_ modify: @escaping @Sendable (HTTPRequest) async throws -> HTTPRequest) -> EventSourceConnection {
        EventSourceConnection(transport: transport, clock: clock, logger: logger, request: request, body: body, strategy: strategy, requestModifiers: requestModifiers + [modify], maximumLineLength: maximumLineLength)
    }

    /// The same connection, ending with ``EventSourceError/lineTooLong`` once a line holds more
    /// than `maximum` bytes.
    func limitingLineLength(to maximum: Int) -> EventSourceConnection {
        EventSourceConnection(transport: transport, clock: clock, logger: logger, request: request, body: body, strategy: strategy, requestModifiers: requestModifiers, maximumLineLength: maximum)
    }

    func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(connection: self)
    }

    struct AsyncIterator: AsyncIteratorProtocol {
        typealias Element = Event
        typealias Failure = EventSourceError

        /// Where the connection is: about to send, reading the body, waiting to reconnect, ending
        /// with an error once the events before it are returned, or done.
        private enum State {
            case connecting
            case open(StreamingResponse.Body.AsyncIterator)
            case waiting(Duration)
            case failing(EventSourceError)
            case closed
        }

        private let connection: EventSourceConnection
        private var state = State.connecting
        // The parser lives in the iterator rather than per response, so the last event ID and the
        // reconnection time it holds outlast each connection.
        private var parser: EventStreamParser
        // A copy per iterator, so a strategy's state (a generator's) isn't shared between
        // iterations.
        private var strategy: any ReconnectionStrategy
        /// How many reconnects have been tried since a stream last delivered bytes, or since the
        /// first connection, if none has.
        private var attempts = 0
        /// The request last sent, after its modifiers, which may change its URL; the request as
        /// given until the first send. Logs name it, so a failure names what was sent.
        private var sent: HTTPRequest
        /// The events of the last chunk not yet returned. One chunk can complete several events,
        /// and each `next()` returns one.
        private var pending = [Event]().makeIterator()

        fileprivate init(connection: EventSourceConnection) {
            self.connection = connection
            sent = connection.request
            // Starting from the caller's own `Last-Event-ID`, a stream resumed from a saved ID
            // keeps resuming from it until the server sends another.
            parser = EventStreamParser(lastEventID: connection.request.headerFields[.lastEventID] ?? "", maximumLineLength: connection.maximumLineLength)
            strategy = connection.strategy
        }

        mutating func next(isolation actor: isolated (any Actor)?) async throws(EventSourceError) -> Event? {
            while true {
                if let event = pending.next() {
                    return event
                }
                switch state {
                case .closed:
                    return nil
                case .failing(let error):
                    close()
                    connection.logger.error("Event stream failed", metadata: sent.logMetadata(failure: error, attempt: attempts))
                    throw error
                case .waiting(let delay):
                    do {
                        try await connection.clock.sleep(for: delay)
                    } catch {
                        // A clock's sleep throws only when the task is cancelled, which ends the
                        // stream without an error.
                        close()
                        return nil
                    }
                    state = .connecting
                case .connecting:
                    let body: StreamingResponse.Body.AsyncIterator?
                    do throws(EventSourceError) {
                        guard !Task.isCancelled,
                              let request = try await connection.modified(connection.request.resuming(from: parser.lastEventID))
                        else {
                            close()
                            return nil
                        }
                        sent = request
                        body = try await connection.open(request, attempt: attempts)
                    } catch {
                        try reconnect(after: error)
                        continue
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
                        guard let error = EventSourceError(error) else {
                            close()
                            return nil
                        }
                        try reconnect(after: error)
                        continue
                    }
                    guard let chunk else {
                        try reconnect(after: nil)
                        continue
                    }
                    // Reset on the body's bytes rather than the 200 head: a server or proxy that
                    // accepts and closes at once would otherwise keep every reconnect at attempt 1.
                    if !chunk.isEmpty {
                        attempts = 0
                    }
                    state = .open(body)
                    var events: [Event] = []
                    do throws(LineTooLong) {
                        try parser.parse(chunk, into: &events)
                    } catch {
                        // Not a reconnect: the same server would likely send the same line again.
                        // The events before the line are returned first.
                        state = .failing(.lineTooLong)
                    }
                    pending = events.makeIterator()
                }
            }
        }

        mutating func next() async throws(EventSourceError) -> Event? {
            try await next(isolation: nil)
        }

        /// Ends the connection, discarding the event in progress, and waits to reconnect as the
        /// strategy says, or ends the stream when it says to stop or the error isn't one that may
        /// pass.
        ///
        /// - Parameter error: Why the connection ended, or `nil` when its body ended.
        /// - Throws: `error`, when the stream ends because of it.
        private mutating func reconnect(after error: EventSourceError?) throws(EventSourceError) {
            parser.finish()
            if let error, !error.isTransient {
                close()
                connection.logger.error("Event stream failed", metadata: sent.logMetadata(failure: error, attempt: attempts))
                throw error
            }
            // Saturating, so a stream that fails for ever never traps on a 32-bit `Int`.
            attempts = attempts == .max ? .max : attempts + 1
            guard let delay = strategy.delay(forAttempt: attempts, reconnectionTime: parser.reconnectionTime) else {
                close()
                if let error {
                    connection.logger.error("Event stream failed", metadata: sent.logMetadata(failure: error, attempt: attempts))
                    throw error
                }
                connection.logger.debug("Event stream ended", metadata: sent.logMetadata(failure: nil, attempt: attempts))
                return
            }
            connection.logger.debug("Reconnecting in \(delay)", metadata: sent.logMetadata(failure: error, attempt: attempts))
            state = .waiting(delay)
        }

        /// Ends the stream: nothing more is read, and the event in progress is discarded.
        private mutating func close() {
            state = .closed
            parser.finish()
        }
    }
}

extension EventSourceConnection {
    /// Sends a request and returns the body of a response that is an event stream, or `nil` when
    /// the task is cancelled.
    ///
    /// - Parameters:
    ///   - request: The request to send, with its last event ID and its modifiers' changes.
    ///   - attempt: How many reconnects in a row this send is, or 0 for the first connection.
    /// - Throws: ``EventSourceError/clientError(_:)`` for a 4xx, ``EventSourceError/serverError(_:)``
    ///   for a 5xx, ``EventSourceError/unexpectedStatus(_:)`` for any other status but 200 OK, or
    ///   ``EventSourceError/unexpectedContentType`` for a response that isn't an event stream, and
    ///   the transport's failure otherwise.
    fileprivate func open(_ request: HTTPRequest, attempt: Int) async throws(EventSourceError) -> StreamingResponse.Body.AsyncIterator? {
        logger.debug("Connecting", metadata: request.logMetadata(failure: nil, attempt: attempt))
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
            throw EventSourceError(status: response.head, answering: request)
        }
        guard response.head.isEventStream else {
            throw .unexpectedContentType
        }
        logger.info("Event stream opened", metadata: request.logMetadata(failure: nil, attempt: attempt))
        return response.body.makeAsyncIterator()
    }
}

extension EventSourceConnection {
    /// A request after every modifier has run on it in order, or `nil` when the task is cancelled
    /// while they run.
    ///
    /// - Parameter request: The request the first modifier gets.
    /// - Throws: ``EventSourceError/requestModificationFailed`` when a modifier throws in a task
    ///   that isn't cancelled.
    fileprivate func modified(_ request: HTTPRequest) async throws(EventSourceError) -> HTTPRequest? {
        var request = request
        for modify in requestModifiers {
            do {
                request = try await modify(request)
            } catch {
                // Only the iterating task's cancellation ends the stream quietly, whatever error
                // the modifier reports it with (an HTTP client's own, say). A CancellationError in
                // a task that isn't cancelled came from elsewhere, such as a shared token fetch
                // another caller cancelled, and ending quietly on it would hide that every
                // reconnect fails.
                guard !Task.isCancelled else {
                    return nil
                }
                throw .requestModificationFailed
            }
        }
        return request
    }
}

extension HTTPField.Name {
    // Can't trap: "Last-Event-ID" is a valid field name token, which is all the initializer checks.
    /// `Last-Event-ID`, which a reconnecting event source sends with the last event ID.
    fileprivate static let lastEventID = HTTPField.Name("Last-Event-ID")!
}

extension HTTPRequest {
    /// The request with `Last-Event-ID` set to a last event ID, or without the field when the ID
    /// is empty, as the WHATWG HTML standard has an event source reconnect.
    fileprivate func resuming(from lastEventID: String) -> HTTPRequest {
        var request = self
        request.headerFields[.lastEventID] = lastEventID.isEmpty ? nil : lastEventID
        return request
    }

    /// The request with the header fields an event source sends: `Accept: text/event-stream` and
    /// `Cache-Control: no-cache`, in place of any values the caller gave them.
    fileprivate var askingForEventStream: HTTPRequest {
        var request = self
        request.headerFields[.accept] = "text/event-stream"
        request.headerFields[.cacheControl] = "no-cache"
        return request
    }
}

extension HTTPRequest {
    /// The request's log metadata (its method, scheme, host, port and path, never its header fields
    /// or query), with the attempt and the failure, if any.
    ///
    /// - Parameters:
    ///   - failure: Why the connection ended, or `nil` when it didn't fail.
    ///   - attempt: How many reconnects in a row this is, or 0 for the first connection.
    fileprivate func logMetadata(failure: EventSourceError?, attempt: Int) -> Logger.Metadata {
        var metadata = logMetadata
        // OpenTelemetry's name for the number of times a request has been sent again.
        metadata["http.request.resend_count"] = "\(attempt)"
        if let failure {
            metadata["error.type"] = "\(failure.type)"
            if let status = failure.status {
                metadata["http.response.status_code"] = "\(status.code)"
            }
        }
        return metadata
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

    /// The response's status, with only the header fields HTTPErrors' `details(receivedAt:)`
    /// reads: every other field (`Set-Cookie`, a proxy's own) may hold a secret.
    fileprivate var keepingDetailsFields: HTTPResponse {
        HTTPResponse(status: status, headerFields: HTTPFields(headerFields.filter { HTTPField.Name.detailsFields.contains($0.name) }))
    }
}

extension URL {
    /// The URL a request was sent to, built from as many of its parts as make one, so a 4xx or 5xx
    /// always gets HTTPErrors' error, whatever the request held.
    ///
    /// - Parameter request: The request as sent, without credentials.
    fileprivate init(sent request: HTTPRequest) {
        // HTTPTypes' own `url` joins the scheme, authority and path as the transport sends them.
        // It's nil for a request missing one of them, which the real transport refuses but a
        // mocked one answers (`events(for:body:)` takes any HTTPRequest), for a CONNECT, and for
        // bytes URL can't parse; fewer parts follow, each less likely to fail.
        if let url = request.url {
            self = url
        } else if let scheme = request.scheme, let authority = request.authority, let url = URL(string: "\(scheme)://\(authority)") {
            self = url
        } else if let path = request.path, let url = URL(string: path) {
            // A relative reference: the path alone, all a request with no scheme or authority has.
            self = url
        } else {
            // Can't fail: `init(fileURLWithPath:)` isn't failable and takes any path, and `/` is
            // absolute, so no working directory (a user's path) is read into the URL.
            self = URL(fileURLWithPath: "/")
        }
    }
}

extension HTTPField.Name {
    /// The header fields a 4xx's or 5xx's `details(receivedAt:)` reads, as the RFCs that define
    /// those statuses name them.
    fileprivate static let detailsFields: Set<HTTPField.Name> = [
        WWWAuthenticate.fieldName, ProxyAuthenticate.fieldName, RetryAfter.fieldName,
        Allow.fieldName, ContentRange.fieldName, Upgrade.fieldName,
    ]
}

extension EventSourceError {
    /// The error for a response whose status isn't 200 OK: HTTPErrors' own for a 4xx or 5xx,
    /// holding only what may be shown (see ``EventSourceError``), and the bare status otherwise.
    ///
    /// - Parameters:
    ///   - response: The response's head.
    ///   - request: The request it answers, as sent.
    fileprivate init(status response: HTTPResponse, answering request: HTTPRequest) {
        let request = request.withoutCredentials
        let url = URL(sent: request)
        do {
            switch response.status.kind {
            case .clientError:
                self = try .clientError(HTTPClientError(request: request, response: response.keepingDetailsFields, data: Data(), url: url))
            case .serverError:
                self = try .serverError(HTTPServerError(request: request, response: response.keepingDetailsFields, data: Data(), url: url))
            case .informational, .successful, .redirection, .invalid:
                self = .unexpectedStatus(response.status)
            }
        } catch {
            // Can't happen: each initializer throws only for a status outside its class, and the
            // switch picked the class. The bare status is still a true answer, so no trap.
            self = .unexpectedStatus(response.status)
        }
    }

    /// The response's status, for a failure that carries one.
    fileprivate var status: HTTPResponse.Status? {
        switch self {
        case .clientError(let error): error.status
        case .serverError(let error): error.status
        case .unexpectedStatus(let status): status
        case .unexpectedContentType, .connectionFailed, .timedOut, .invalidRequest, .tooManyRedirects, .invalidResponse, .requestModificationFailed, .undecodableData, .lineTooLong: nil
        }
    }

    /// Whether the failure may pass, so the event source reconnects: a connection that couldn't be
    /// opened, dropped or timed out, or a response that isn't valid HTTP, all of which the WHATWG
    /// HTML standard's fetch reports as a network error, after which an event source reestablishes
    /// the connection. A response that isn't an event stream and a request that can't be sent
    /// would fail the same way again. A request modifier that throws is the caller's own code,
    /// which knows better than the event source whether its failure may pass, so any retry
    /// belongs inside the modifier.
    fileprivate var isTransient: Bool {
        switch self {
        case .connectionFailed, .timedOut, .invalidResponse: true
        case .clientError, .serverError, .unexpectedStatus, .unexpectedContentType, .invalidRequest, .tooManyRedirects, .requestModificationFailed, .undecodableData, .lineTooLong: false
        }
    }

    /// The error's case name alone, without its payload: a status's reason phrase comes from the
    /// server, so only its code is logged, under its own key.
    fileprivate var type: String {
        switch self {
        case .clientError: "clientError"
        case .serverError: "serverError"
        case .unexpectedStatus: "unexpectedStatus"
        case .unexpectedContentType: "unexpectedContentType"
        case .connectionFailed: "connectionFailed"
        case .timedOut: "timedOut"
        case .invalidRequest: "invalidRequest"
        case .tooManyRedirects: "tooManyRedirects"
        case .invalidResponse: "invalidResponse"
        case .requestModificationFailed: "requestModificationFailed"
        case .undecodableData: "undecodableData"
        case .lineTooLong: "lineTooLong"
        }
    }

    /// The event source error a transport error stands for, or `nil` when the iterating task is
    /// cancelled, which ends the stream without one.
    fileprivate init?(_ error: TransportError) {
        switch error {
        case .connectionFailed: self = .connectionFailed
        case .timedOut: self = .timedOut
        case .invalidRequest: self = .invalidRequest
        case .tooManyRedirects: self = .tooManyRedirects
        case .invalidResponse: self = .invalidResponse
        case .cancelled:
            // Only the iterating task's cancellation ends the stream quietly, as with a request
            // modifier's error. A transport that reports cancelled in a task that isn't (its
            // client cancelled the request itself, say) dropped the connection under the caller,
            // so the event source reconnects as it does for any dropped connection. Ending
            // quietly would look like a stream that finished, which one that reconnects never
            // does, and would hide the failure.
            guard !Task.isCancelled else { return nil }
            self = .connectionFailed
        }
    }
}

#endif
