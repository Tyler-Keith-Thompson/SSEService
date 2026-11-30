// StreamingResponse.Body, the body's chunks behind one concrete type. Each test is self-contained.
// No test sleeps: an AsyncStream's continuation hands the body exactly the chunks a test yields.

// Not on WASI, which doesn't build Connection.
#if !os(WASI)

import Connection
import HTTPTypes
import Testing

@Suite("StreamingResponse.Body", .timeLimit(.minutes(1)))
struct StreamingResponseBodyTests {
    @Test("An empty body ends without a chunk")
    func emptyBody() async {
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        continuation.finish()
        let expected: [[UInt8]] = []
        let sut = StreamingResponse.Body(chunks)

        var actual: [[UInt8]] = []
        do throws(TransportError) {
            for try await chunk in sut {
                actual.append(chunk)
            }
        } catch {
            Issue.record("The body threw \(error)")
        }

        #expect(actual == expected)
    }

    @Test("A body of one chunk delivers that chunk, then ends")
    func oneChunk() async throws {
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        let expected: [[UInt8]] = [Array("data: x\n\n".utf8)]
        continuation.yield(expected[0])
        continuation.finish()
        let sut = StreamingResponse.Body(chunks)

        var actual: [[UInt8]] = []
        for try await chunk in sut {
            actual.append(chunk)
        }

        #expect(actual == expected)
    }

    @Test("A chunk is delivered as soon as it arrives, while the stream stays open")
    func deliveredBeforeStreamEnds() async throws {
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        let expected: [UInt8] = Array("data: x\n\n".utf8)
        let sut = StreamingResponse.Body(chunks)
        var iterator = sut.makeAsyncIterator()
        continuation.yield(expected)

        let actual = try await iterator.next()

        #expect(actual == expected)
        continuation.finish()
    }

    @Test("An empty chunk is delivered as a chunk, not as the end of the body")
    func emptyChunk() async throws {
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        let expected: [[UInt8]] = [[], [0x61]]
        for chunk in expected {
            continuation.yield(chunk)
        }
        continuation.finish()
        let sut = StreamingResponse.Body(chunks)

        var actual: [[UInt8]] = []
        for try await chunk in sut {
            actual.append(chunk)
        }

        #expect(actual == expected)
    }

    @Test("The base's TransportError is thrown with its type, after the chunks before it")
    func baseErrorSurfaces() async {
        // A base whose Failure is TransportError, which AsyncThrowingStream's `any Error` can't
        // show: one chunk, then connectionFailed.
        struct Chunks: AsyncSequence, Sendable {
            let chunk: [UInt8]

            func makeAsyncIterator() -> Iterator { Iterator(chunk: chunk) }

            struct Iterator: AsyncIteratorProtocol {
                var chunk: [UInt8]?

                mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
                    guard let chunk else { throw .connectionFailed }
                    self.chunk = nil
                    return chunk
                }

                mutating func next() async throws(TransportError) -> [UInt8]? {
                    try await next(isolation: nil)
                }
            }
        }
        let expected: [[UInt8]] = [Array("data: a\n".utf8)]
        let expectedError = TransportError.connectionFailed
        let sut = StreamingResponse.Body(Chunks(chunk: expected[0]))

        var actual: [[UInt8]] = []
        var actualError: TransportError?
        do throws(TransportError) {
            for try await chunk in sut {
                actual.append(chunk)
            }
        } catch {
            actualError = error
        }

        #expect(actual == expected)
        #expect(actualError == expectedError)
    }

    @Test("Iterating a body twice reads its base twice")
    func eachIteratorReadsBase() async throws {
        // A base that yields the same chunks to every iterator, so each pass sees them all.
        struct Repeating: AsyncSequence, Sendable {
            let chunks: [[UInt8]]

            func makeAsyncIterator() -> Iterator { Iterator(chunks: chunks[...]) }

            struct Iterator: AsyncIteratorProtocol {
                var chunks: ArraySlice<[UInt8]>

                mutating func next(isolation actor: isolated (any Actor)?) async throws(TransportError) -> [UInt8]? {
                    chunks.popFirst()
                }

                mutating func next() async throws(TransportError) -> [UInt8]? {
                    try await next(isolation: nil)
                }
            }
        }
        let expected: [[UInt8]] = [[1, 2], [3]]
        let sut = StreamingResponse.Body(Repeating(chunks: expected))

        var first: [[UInt8]] = []
        for try await chunk in sut {
            first.append(chunk)
        }
        var actual: [[UInt8]] = []
        for try await chunk in sut {
            actual.append(chunk)
        }

        #expect(first == expected)
        #expect(actual == expected)
    }

    @Test("A response holds the head and body it was built from")
    func responseHoldsParts() async throws {
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        let expectedHead = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
        let expectedChunks: [[UInt8]] = [[0x3a]]
        continuation.yield(expectedChunks[0])
        continuation.finish()

        let actual = StreamingResponse(head: expectedHead, body: .init(chunks))

        var actualChunks: [[UInt8]] = []
        for try await chunk in actual.body {
            actualChunks.append(chunk)
        }
        #expect(actual.head == expectedHead)
        #expect(actualChunks == expectedChunks)
    }
}

#endif
