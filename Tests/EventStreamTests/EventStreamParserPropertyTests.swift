// Property tests against a naive reference: random events, written out as an event stream by a
// serializer in the test, parse back to themselves. Each test is self-contained; see
// EventStreamParserTests.swift.

import EventStream
import PropertyBased
import SSEServiceTestSupport
import Testing

@Suite("EventStreamParser: properties")
struct EventStreamParserPropertyTests {
    @Test("Serializing random events and parsing them back yields the same events", .tags(.randomized))
    func roundTrip() async throws {
        // Field values hold no CR, LF or NUL; data lines may hold colons, leading spaces and
        // characters of several bytes.
        let characters: [Character] = ["a", "B", " ", ":", "é", "👋🏽", "\u{FEFF}"]
        let text = Gen.element(of: characters).map { $0! }.array(of: 0 ... 5).map { String($0) }
        let type = Gen.element(of: ["message", "add", "remove", "update"]).map { $0! }
        let lines = text.array(of: 1 ... 3)
        let id = Gen.element(of: ["1", "2", "a b", "é"]).map { $0! }.optional
        let retry = Gen.int(in: 0 ... 100_000).optional
        let events = zip(type, lines, id, retry).array(of: 0 ... 8)
        let terminator = Gen.element(of: ["\n", "\r", "\r\n"]).map { $0! }
        await propertyCheck(count: 500, input: events, terminator) { fields, terminator in
            let expected = fields.map { type, lines, id, retry in
                Event(type: type, data: lines.joined(separator: "\n"), id: id, retry: retry.map { .milliseconds($0) })
            }
            func serialize() -> String {
                var stream = ""
                var lastEventID = ""
                for (type, lines, id, retry) in fields {
                    stream += "event: \(type)\(terminator)"
                    for line in lines {
                        stream += "data: \(line)\(terminator)"
                    }
                    if (id ?? "") != lastEventID {
                        stream += id.map { "id: \($0)\(terminator)" } ?? "id\(terminator)"
                        lastEventID = id ?? ""
                    }
                    if let retry {
                        stream += "retry: \(retry)\(terminator)"
                    }
                    stream += terminator
                }
                return stream
            }
            var sut = EventStreamParser()

            let actual = try sut.parse(Array(serialize().utf8))

            #expect(actual == expected)
        }
    }

    @Test("A retry of any run of digits is its base-ten value, clamped to Int64.max", .tags(.randomized))
    func retryDigitRuns() async throws {
        // Mostly zeros, so runs with long leading zeros and short values stay common alongside
        // runs past Int64's 19 digits.
        let digits: [Character] = ["0", "0", "0", "1", "5", "9"]
        let run = Gen.element(of: digits).map { $0! }.array(of: 1 ... 40).map { String($0) }
        await propertyCheck(count: 500, input: run) { run in
            // The naive reference: Int64(_:) parses every all-digits string except one too large.
            let expected: Duration? = .milliseconds(Int64(run) ?? .max)
            let input = Array("retry: \(run)\n\n".utf8)
            var sut = EventStreamParser()

            _ = try sut.parse(input)

            #expect(sut.reconnectionTime == expected)
        }
    }

    @Test("Parsing never dispatches more events than the stream has blank lines", .tags(.randomized))
    func boundedByBlankLines() async throws {
        let bytes: [UInt8] = Array("data: x\r\n:id\0retry9".utf8)
        let input = Gen.element(of: bytes).map { $0! }.array(of: 0 ... 64)
        await propertyCheck(count: 500, input: input) { input in
            let terminators = input.filter { $0 == 0x0A || $0 == 0x0D }.count
            var sut = EventStreamParser()

            let actual = try sut.parse(input)

            #expect(actual.count <= terminators / 2)
        }
    }
}
