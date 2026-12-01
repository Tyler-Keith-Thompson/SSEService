// Property tests against a naive reference: random events, written out as an event stream by a
// serializer in the test and split into random chunks, come out of the production EventSource as
// the same events, and a random status other than 200 throws the error its class names. Each test
// is self-contained; see EventSourceTests.swift.

// Not on WASI, which doesn't build ServerSentEvents.
#if !os(WASI)

import Clocks
import Connection
import DependencyInjection
import EventStream
import HTTPTypes
import Logging
import Mockable
import PropertyBased
import ServerSentEvents
import SSEServiceTestSupport
import Testing

@Suite("EventSource: properties", .timeLimit(.minutes(1)))
struct EventSourcePropertyTests {
    @Test("Random events serialized into random chunks come out of the event source unchanged", .tags(.randomized))
    func roundTripThroughChunks() async {
        // Field values hold no CR, LF or NUL; data lines may hold colons, leading spaces and
        // characters of several bytes, which a chunk boundary can split.
        let characters: [Character] = ["a", "B", " ", ":", "é", "👋🏽"]
        let text = Gen.element(of: characters).map { $0! }.array(of: 0 ... 5).map { String($0) }
        let type = Gen.element(of: ["message", "add", "remove"]).map { $0! }
        let lines = text.array(of: 1 ... 3)
        let id = Gen.element(of: ["1", "2", "a b"]).map { $0! }.optional
        let events = zip(type, lines, id).array(of: 0 ... 8)
        let chunkSizes = Gen.int(in: 1 ... 9).array(of: 1 ... 6)
        await propertyCheck(count: 200, input: events, chunkSizes) { fields, chunkSizes in
            let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
            let head = HTTPResponse(status: .ok, headerFields: [.contentType: "text/event-stream"])
            let expected = fields.map { type, lines, id in
                Event(type: type, data: lines.joined(separator: "\n"), id: id)
            }
            func serialize() -> [UInt8] {
                var stream = ""
                var lastEventID = ""
                for (type, lines, id) in fields {
                    stream += "event: \(type)\n"
                    for line in lines {
                        stream += "data: \(line)\n"
                    }
                    if (id ?? "") != lastEventID {
                        stream += id.map { "id: \($0)\n" } ?? "id\n"
                        lastEventID = id ?? ""
                    }
                    stream += "\n"
                }
                return Array(stream.utf8)
            }
            func split(_ bytes: [UInt8]) -> [[UInt8]] {
                var chunks: [[UInt8]] = []
                var rest = bytes[...]
                var index = 0
                while !rest.isEmpty {
                    let size = chunkSizes[index % chunkSizes.count]
                    index += 1
                    chunks.append(Array(rest.prefix(size)))
                    rest = rest.dropFirst(size)
                }
                return chunks
            }
            let (body, continuation) = AsyncStream<[UInt8]>.makeStream()
            for chunk in split(serialize()) {
                continuation.yield(chunk)
            }
            continuation.finish()
            let mock = MockHTTPTransport()
            given(mock).send(.any, body: .any).willReturn(StreamingResponse(head: head, body: .init(body)))

            await withTestContainer {
                Container.eventSourceTransport.register { mock }
                Container.eventSourceClock.register { AnyClock(TestClock()) }
                Container.eventSource.useProduction()
                Container.eventSourceLogger.register { Logger(label: "test", factory: { _ in SwiftLogNoOpLogHandler() }) }
                let sut = Container.eventSource()

                var actual: [Event] = []
                do throws(EventSourceError) {
                    for try await event in sut.events(for: request, body: nil).reconnecting(with: .never) {
                        actual.append(event)
                    }
                } catch {
                    Issue.record("The event source threw \(error)")
                }

                #expect(actual == expected)
            }
        }
    }

    @Test(
        "Any status but 200 throws clientError for 400 through 499, serverError for 500 through 599, and unexpectedStatus otherwise, holding that status",
        .tags(.randomized)
    )
    func statusClassifiesError() async {
        // 100 through 999 without 200: the draw skips over it.
        let codes = Gen.int(in: 100 ... 998).map { $0 < 200 ? $0 : $0 + 1 }
        await propertyCheck(count: 300, input: codes) { code in
            let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
            let head = HTTPResponse(status: .init(code: code), headerFields: [.contentType: "text/event-stream"])
            let expectedCase = switch code {
            case 400 ... 499: "clientError"
            case 500 ... 599: "serverError"
            default: "unexpectedStatus"
            }
            let expectedCode = code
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

                var actualCase: String?
                var actualCode: Int?
                do throws(EventSourceError) {
                    for try await _ in sut.events(for: request, body: nil) {}
                } catch .clientError(let error) {
                    actualCase = "clientError"
                    actualCode = error.status.code
                } catch .serverError(let error) {
                    actualCase = "serverError"
                    actualCode = error.status.code
                } catch .unexpectedStatus(let status) {
                    actualCase = "unexpectedStatus"
                    actualCode = status.code
                } catch {
                    Issue.record("The event source threw \(error)")
                }

                #expect(actualCase == expectedCase)
                #expect(actualCode == expectedCode)
            }
        }
    }
}

#endif
