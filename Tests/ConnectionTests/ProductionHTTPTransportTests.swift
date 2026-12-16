// The production transport, resolved with `Container.eventSourceTransport.useProduction()`, against
// an HTTP server each test starts on 127.0.0.1 with swift-nio. Each test is self-contained: it
// declares its own server handler and binds its own port.
//
// Nothing sleeps. The handler hands each complete request, with its channel, to the test through
// an AsyncStream, and the test writes the response parts itself, so every byte the client sees was
// written at a point the test chose. channelInactive reaches the test the same way.

// Not on WASI, which doesn't build Connection.
#if !os(WASI)

import Connection
import DependencyInjection
import HTTPTypes
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix
import Testing

@Suite("The production HTTPTransport", .timeLimit(.minutes(1)))
struct ProductionHTTPTransportTests {
    @Test("A body chunk is delivered as soon as the server writes it, while the connection stays open")
    func deliversChunkBeforeServerWritesMore() async throws {
        struct Received: Sendable {
            let head: HTTPRequestHead
            let channel: any Channel
        }
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = HTTPServerRequestPart
            let requests: AsyncStream<Received>.Continuation
            var head: HTTPRequestHead?

            init(requests: AsyncStream<Received>.Continuation) {
                self.requests = requests
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                switch unwrapInboundIn(data) {
                case .head(let head):
                    self.head = head
                case .body:
                    break
                case .end:
                    if let head {
                        requests.yield(Received(head: head, channel: context.channel))
                    }
                }
            }
        }
        let (requests, requestsContinuation) = AsyncStream<Received>.makeStream()
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler(requests: requestsContinuation))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:\(port)", path: "/stream")
        let expectedStatus = HTTPResponse.Status.ok
        let expectedContentType = "text/event-stream"
        let expectedFirst: [UInt8] = Array("data: xy\n\n".utf8)
        let expectedSecond: [UInt8] = Array("data: z\n\n".utf8)
        let responseHead = HTTPResponseHead(version: .http1_1, status: .ok, headers: ["Content-Type": "text/event-stream"])

        try await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            async let sent = sut.send(request, body: nil)
            var serverRequests = requests.makeAsyncIterator()
            let received = try #require(await serverRequests.next())
            try await received.channel.writeAndFlush(HTTPServerResponsePart.head(responseHead))
            let actual = try await sent
            var body = actual.body.makeAsyncIterator()
            try await received.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: expectedFirst))))
            let actualFirst = try await body.next()
            try await received.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: expectedSecond))))
            let actualSecond = try await body.next()
            try await received.channel.writeAndFlush(HTTPServerResponsePart.end(nil))
            let actualEnd = try await body.next()

            #expect(actual.head.status == expectedStatus)
            #expect(actual.head.headerFields[.contentType] == expectedContentType)
            #expect(actualFirst == expectedFirst)
            #expect(actualSecond == expectedSecond)
            #expect(actualEnd == nil)
        }
        try await server.close()
    }

    @Test("A 307 is followed to its Location with the original method and body")
    func follows307WithMethodAndBody() async throws {
        struct Received: Sendable {
            let head: HTTPRequestHead
            let body: [UInt8]
            let channel: any Channel
        }
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = HTTPServerRequestPart
            let requests: AsyncStream<Received>.Continuation
            var head: HTTPRequestHead?
            var body: [UInt8] = []

            init(requests: AsyncStream<Received>.Continuation) {
                self.requests = requests
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                switch unwrapInboundIn(data) {
                case .head(let head):
                    self.head = head
                    body = []
                case .body(let buffer):
                    body += buffer.readableBytesView
                case .end:
                    if let head {
                        requests.yield(Received(head: head, body: body, channel: context.channel))
                    }
                }
            }
        }
        let (requests, requestsContinuation) = AsyncStream<Received>.makeStream()
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler(requests: requestsContinuation))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let requestBody: [UInt8] = Array("{\"since\":1}".utf8)
        let request = HTTPRequest(method: .post, scheme: "http", authority: "127.0.0.1:\(port)", path: "/old")
        let redirectHead = HTTPResponseHead(version: .http1_1, status: .temporaryRedirect, headers: ["Location": "/stream", "Content-Length": "0"])
        let streamHead = HTTPResponseHead(version: .http1_1, status: .ok, headers: ["Content-Type": "text/event-stream"])
        let expectedOldURI = "/old"
        let expectedURI = "/stream"
        let expectedMethod = NIOHTTP1.HTTPMethod.POST
        let expectedChunk: [UInt8] = Array("data: xy\n\n".utf8)

        try await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            async let sent = sut.send(request, body: requestBody)
            var serverRequests = requests.makeAsyncIterator()
            let old = try #require(await serverRequests.next())
            try await old.channel.writeAndFlush(HTTPServerResponsePart.head(redirectHead))
            try await old.channel.writeAndFlush(HTTPServerResponsePart.end(nil))
            let redirected = try #require(await serverRequests.next())
            try await redirected.channel.writeAndFlush(HTTPServerResponsePart.head(streamHead))
            try await redirected.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: expectedChunk))))
            try await redirected.channel.writeAndFlush(HTTPServerResponsePart.end(nil))
            let actual = try await sent
            var actualChunks: [UInt8] = []
            for try await chunk in actual.body {
                actualChunks += chunk
            }

            #expect(old.head.uri == expectedOldURI)
            #expect(redirected.head.uri == expectedURI)
            #expect(redirected.head.method == expectedMethod)
            #expect(redirected.body == requestBody)
            #expect(actual.head.status == .ok)
            #expect(actualChunks == expectedChunk)
        }
        try await server.close()
    }

    @Test("Cancelling the task reading the body closes the connection")
    func cancellingReaderClosesConnection() async throws {
        struct Received: Sendable {
            let channel: any Channel
        }
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = HTTPServerRequestPart
            let requests: AsyncStream<Received>.Continuation
            let closed: AsyncStream<Void>.Continuation

            init(requests: AsyncStream<Received>.Continuation, closed: AsyncStream<Void>.Continuation) {
                self.requests = requests
                self.closed = closed
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                if case .end = unwrapInboundIn(data) {
                    requests.yield(Received(channel: context.channel))
                }
            }

            func channelInactive(context: ChannelHandlerContext) {
                closed.yield()
                context.fireChannelInactive()
            }
        }
        let (requests, requestsContinuation) = AsyncStream<Received>.makeStream()
        let (closed, closedContinuation) = AsyncStream<Void>.makeStream()
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    // Without pipelining assistance, so the server keeps reading while its response is
                    // open: off macOS (iOS, tvOS, watchOS and visionOS) NIOPosix learns of the client's
                    // close only by reading it, and the pipelining handler holds reads until the
                    // response ends, so channelInactive would never come.
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline(withPipeliningAssistance: false)
                    try channel.pipeline.syncOperations.addHandler(Handler(requests: requestsContinuation, closed: closedContinuation))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:\(port)", path: "/stream")
        let responseHead = HTTPResponseHead(version: .http1_1, status: .ok, headers: ["Content-Type": "text/event-stream"])
        let chunk: [UInt8] = Array("data: xy\n\n".utf8)
        let (delivered, deliveredContinuation) = AsyncStream<[UInt8]>.makeStream()

        try await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let transport = Container.eventSourceTransport()
            async let sent = transport.send(request, body: nil)
            var serverRequests = requests.makeAsyncIterator()
            let received = try #require(await serverRequests.next())
            try await received.channel.writeAndFlush(HTTPServerResponsePart.head(responseHead))
            let response = try await sent
            let sut = Task {
                for try await chunk in response.body {
                    deliveredContinuation.yield(chunk)
                }
            }
            try await received.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: chunk))))
            var deliveredChunks = delivered.makeAsyncIterator()
            _ = await deliveredChunks.next()

            sut.cancel()

            var closedConnections = closed.makeAsyncIterator()
            let actual: Void? = await closedConnections.next()
            #expect(actual != nil)
            _ = await sut.result
        }
        try await server.close()
    }

    @Test("Reading the body in a cancelled task throws cancelled")
    func cancelledReaderThrowsCancelled() async throws {
        struct Received: Sendable {
            let channel: any Channel
        }
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = HTTPServerRequestPart
            let requests: AsyncStream<Received>.Continuation

            init(requests: AsyncStream<Received>.Continuation) {
                self.requests = requests
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                if case .end = unwrapInboundIn(data) {
                    requests.yield(Received(channel: context.channel))
                }
            }
        }
        let (requests, requestsContinuation) = AsyncStream<Received>.makeStream()
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler(requests: requestsContinuation))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:\(port)", path: "/stream")
        let responseHead = HTTPResponseHead(version: .http1_1, status: .ok, headers: ["Content-Type": "text/event-stream"])
        let chunk: [UInt8] = Array("data: xy\n\n".utf8)
        let expected = TransportError.cancelled
        let (delivered, deliveredContinuation) = AsyncStream<[UInt8]>.makeStream()

        try await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let transport = Container.eventSourceTransport()
            async let sent = transport.send(request, body: nil)
            var serverRequests = requests.makeAsyncIterator()
            let received = try #require(await serverRequests.next())
            try await received.channel.writeAndFlush(HTTPServerResponsePart.head(responseHead))
            let response = try await sent
            let sut = Task {
                for try await chunk in response.body {
                    deliveredContinuation.yield(chunk)
                }
            }
            try await received.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: chunk))))
            var deliveredChunks = delivered.makeAsyncIterator()
            _ = await deliveredChunks.next()

            sut.cancel()

            // `Task.value` throws `any Error` even from a typed-throws closure, so the cast recovers
            // the type. (A typed-throws closure here also crashes Swift 6.4.2's IRGen.)
            var actual: TransportError?
            do {
                try await sut.value
            } catch {
                actual = error as? TransportError
            }
            #expect(actual == expected)
        }
        try await server.close()
    }

    @Test("A request sent from a cancelled task throws cancelled")
    func cancelledSendThrowsCancelled() async throws {
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:9", path: "/stream")
        let expected = TransportError.cancelled

        await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let transport = Container.eventSourceTransport()
            let sut = Task { () async throws -> StreamingResponse in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await transport.send(request, body: nil)
            }

            // `Task.value` throws `any Error` even from a typed-throws closure, so the cast recovers
            // the type. (A typed-throws closure here also crashes Swift 6.4.2's IRGen.)
            var actual: TransportError?
            do {
                _ = try await sut.value
            } catch {
                actual = error as? TransportError
            }

            #expect(actual == expected)
        }
    }

    @Test("The request's method and header fields reach the server")
    func sendsMethodAndHeaderFields() async throws {
        struct Received: Sendable {
            let head: HTTPRequestHead
            let channel: any Channel
        }
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = HTTPServerRequestPart
            let requests: AsyncStream<Received>.Continuation
            var head: HTTPRequestHead?

            init(requests: AsyncStream<Received>.Continuation) {
                self.requests = requests
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                switch unwrapInboundIn(data) {
                case .head(let head):
                    self.head = head
                case .body:
                    break
                case .end:
                    if let head {
                        requests.yield(Received(head: head, channel: context.channel))
                    }
                }
            }
        }
        let (requests, requestsContinuation) = AsyncStream<Received>.makeStream()
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler(requests: requestsContinuation))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let lastEventID = HTTPField.Name("Last-Event-ID")
        let request = HTTPRequest(
            method: .get,
            scheme: "http",
            authority: "127.0.0.1:\(port)",
            path: "/stream?topic=a",
            headerFields: [.accept: "text/event-stream", try #require(lastEventID): "7"]
        )
        let expectedMethod = NIOHTTP1.HTTPMethod.GET
        let expectedURI = "/stream?topic=a"
        let expectedAccept = ["text/event-stream"]
        let expectedLastEventID = ["7"]
        let responseHead = HTTPResponseHead(version: .http1_1, status: .noContent, headers: ["Content-Length": "0"])

        try await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            async let sent = sut.send(request, body: nil)
            var serverRequests = requests.makeAsyncIterator()
            let actual = try #require(await serverRequests.next())
            try await actual.channel.writeAndFlush(HTTPServerResponsePart.head(responseHead))
            try await actual.channel.writeAndFlush(HTTPServerResponsePart.end(nil))
            let response = try await sent

            #expect(actual.head.method == expectedMethod)
            #expect(actual.head.uri == expectedURI)
            #expect(actual.head.headers["Accept"] == expectedAccept)
            #expect(actual.head.headers["Last-Event-ID"] == expectedLastEventID)
            #expect(response.head.status == .noContent)
        }
        try await server.close()
    }

    @Test("A port with nothing listening throws connectionFailed")
    func nothingListeningThrowsConnectionFailed() async throws {
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        try await server.close()
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:\(port)", path: "/stream")
        let expected = TransportError.connectionFailed

        await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            var actual: TransportError?
            do throws(TransportError) {
                _ = try await sut.send(request, body: nil)
            } catch {
                actual = error
            }

            #expect(actual == expected)
        }
    }

    @Test("A connection the server closes before the body ends throws connectionFailed from the body")
    func closedMidBodyThrowsConnectionFailed() async throws {
        struct Received: Sendable {
            let channel: any Channel
        }
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = HTTPServerRequestPart
            let requests: AsyncStream<Received>.Continuation

            init(requests: AsyncStream<Received>.Continuation) {
                self.requests = requests
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                if case .end = unwrapInboundIn(data) {
                    requests.yield(Received(channel: context.channel))
                }
            }
        }
        let (requests, requestsContinuation) = AsyncStream<Received>.makeStream()
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler(requests: requestsContinuation))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:\(port)", path: "/stream")
        let responseHead = HTTPResponseHead(version: .http1_1, status: .ok, headers: ["Content-Type": "text/event-stream"])
        let expectedChunks: [[UInt8]] = [Array("data: xy\n\n".utf8)]
        let expected = TransportError.connectionFailed

        try await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            async let sent = sut.send(request, body: nil)
            var serverRequests = requests.makeAsyncIterator()
            let received = try #require(await serverRequests.next())
            try await received.channel.writeAndFlush(HTTPServerResponsePart.head(responseHead))
            let response = try await sent
            var body = response.body.makeAsyncIterator()
            try await received.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(ByteBuffer(bytes: expectedChunks[0]))))
            var actualChunks: [[UInt8]] = []
            if let chunk = try await body.next() {
                actualChunks.append(chunk)
            }
            try await received.channel.close()
            var actual: TransportError?
            do throws(TransportError) {
                _ = try await body.next()
            } catch {
                actual = error
            }

            #expect(actualChunks == expectedChunks)
            #expect(actual == expected)
        }
        try await server.close()
    }

    @Test("A redirect back to a URL already visited throws tooManyRedirects")
    func redirectCycleThrowsTooManyRedirects() async throws {
        // Answers every request with a redirect to /loop, so following it never ends.
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = HTTPServerRequestPart
            typealias OutboundOut = HTTPServerResponsePart

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                guard case .end = unwrapInboundIn(data) else { return }
                let head = HTTPResponseHead(version: .http1_1, status: .temporaryRedirect, headers: ["Location": "/loop", "Content-Length": "0"])
                context.write(wrapOutboundOut(.head(head)), promise: nil)
                context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
            }
        }
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler())
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:\(port)", path: "/loop")
        let expected = TransportError.tooManyRedirects

        await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            var actual: TransportError?
            do throws(TransportError) {
                _ = try await sut.send(request, body: nil)
            } catch {
                actual = error
            }

            #expect(actual == expected)
        }
        try await server.close()
    }

    @Test("A response that isn't HTTP throws invalidResponse")
    func notHTTPThrowsInvalidResponse() async throws {
        // Answers the first bytes of a request with a line that is no HTTP status line.
        final class Handler: ChannelInboundHandler {
            typealias InboundIn = ByteBuffer
            typealias OutboundOut = ByteBuffer

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                context.writeAndFlush(wrapOutboundOut(ByteBuffer(string: "NOT HTTP AT ALL\r\n\r\n")), promise: nil)
            }
        }
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(Handler())
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()
        let port = try #require(server.localAddress?.port)
        let request = HTTPRequest(method: .get, scheme: "http", authority: "127.0.0.1:\(port)", path: "/stream")
        let expected = TransportError.invalidResponse

        await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            var actual: TransportError?
            do throws(TransportError) {
                _ = try await sut.send(request, body: nil)
            } catch {
                actual = error
            }

            #expect(actual == expected)
        }
        try await server.close()
    }

    @Test("A request whose scheme isn't http or https throws invalidRequest")
    func unsupportedSchemeThrowsInvalidRequest() async {
        let request = HTTPRequest(method: .get, scheme: "ftp", authority: "127.0.0.1", path: "/stream")
        let expected = TransportError.invalidRequest

        await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            var actual: TransportError?
            do throws(TransportError) {
                _ = try await sut.send(request, body: nil)
            } catch {
                actual = error
            }

            #expect(actual == expected)
        }
    }

    @Test("A request with no authority throws invalidRequest")
    func missingAuthorityThrowsInvalidRequest() async {
        let request = HTTPRequest(method: .get, scheme: "http", authority: nil, path: "/stream")
        let expected = TransportError.invalidRequest

        await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            var actual: TransportError?
            do throws(TransportError) {
                _ = try await sut.send(request, body: nil)
            } catch {
                actual = error
            }

            #expect(actual == expected)
        }
    }

    @Test("A request whose authority makes no URL throws invalidRequest")
    func malformedAuthorityThrowsInvalidRequest() async {
        let request = HTTPRequest(method: .get, scheme: "http", authority: "[::1", path: "/stream")
        let expected = TransportError.invalidRequest

        await withTestContainer {
            Container.eventSourceTransport.useProduction()
            Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
            let sut = Container.eventSourceTransport()

            var actual: TransportError?
            do throws(TransportError) {
                _ = try await sut.send(request, body: nil)
            } catch {
                actual = error
            }

            #expect(actual == expected)
        }
    }
}

#endif
