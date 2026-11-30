// Property tests against a naive reference: a body delivers exactly the chunks its base yields, in
// order, as an array of the same chunks would. Each test is self-contained.

// Not on WASI, which doesn't build Connection.
#if !os(WASI)

import Connection
import PropertyBased
import SSEServiceTestSupport
import Testing

@Suite("StreamingResponse.Body: properties", .timeLimit(.minutes(1)))
struct StreamingResponseBodyPropertyTests {
    @Test("A body delivers its base's chunks unchanged and in order", .tags(.randomized))
    func deliversChunksInOrder() async {
        let chunks = Gen.uint8().array(of: 0 ... 16).array(of: 0 ... 8)
        await propertyCheck(count: 300, input: chunks) { expected in
            let (base, continuation) = AsyncStream<[UInt8]>.makeStream()
            for chunk in expected {
                continuation.yield(chunk)
            }
            continuation.finish()
            let sut = StreamingResponse.Body(base)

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
    }
}

#endif
