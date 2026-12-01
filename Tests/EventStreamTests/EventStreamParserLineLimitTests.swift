// EventStreamParser's maximum line length. Each test is self-contained; see
// EventStreamParserTests.swift.

import EventStream
import PropertyBased
import SSEServiceTestSupport
import Testing

@Suite("EventStreamParser: line length limit")
struct EventStreamParserLineLimitTests {
    @Test("By default a parser has no limit, and a long line parses")
    func unlimitedByDefault() throws {
        let value = String(repeating: "x", count: 100_000)
        let input = Array("data: \(value)\n\n".utf8)
        let expected = [Event(data: value)]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
        #expect(sut.maximumLineLength == nil)
    }

    @Test("A line exactly at the limit parses; its terminator doesn't count")
    func lineAtLimitParses() throws {
        let input = Array("data: 0123\r\n\r\n".utf8)
        let expected = [Event(data: "0123")]
        var sut = EventStreamParser(maximumLineLength: 10)

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("A line one byte past the limit throws LineTooLong")
    func lineOverLimitThrows() {
        let input = Array("data: 01234\n\n".utf8)
        var sut = EventStreamParser(maximumLineLength: 10)

        #expect(throws: LineTooLong()) {
            try sut.parse(input)
        }
    }

    @Test("A line with no terminator, split across one-byte chunks, throws once its bytes pass the limit")
    func unterminatedLineAcrossChunksThrows() {
        let input = Array("data: 0123456789".utf8)
        let limit = 10
        let expectedThrowingChunk = limit
        var sut = EventStreamParser(maximumLineLength: limit)

        var actual: Int?
        for (index, byte) in input.enumerated() {
            do throws(LineTooLong) {
                _ = try sut.parse(CollectionOfOne(byte))
            } catch {
                actual = index
                break
            }
        }

        #expect(actual == expectedThrowingChunk)
    }

    @Test("A leading byte order mark doesn't count toward the first line")
    func byteOrderMarkNotCounted() throws {
        let input: [UInt8] = [0xEF, 0xBB, 0xBF] + Array("data: 0123\n\n".utf8)
        let expected = [Event(data: "0123")]
        var sut = EventStreamParser(maximumLineLength: 10)

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("A first byte that may start a byte order mark counts toward the line once the next byte shows it doesn't")
    func byteOrderMarkPrefixCountedOnceKnown() throws {
        // From a fuzzer crash: the stream [0xEF, LF] with a limit of 0, in one-byte chunks.
        let first: [UInt8] = [0xEF]
        let second: [UInt8] = [0x0A]
        var sut = EventStreamParser(maximumLineLength: 0)

        let actual = try sut.parse(first)

        #expect(actual.isEmpty)
        #expect(throws: LineTooLong()) {
            try sut.parse(second)
        }
    }

    @Test("After throwing, the parser has finished the stream: the next chunk starts a new one, keeping the last event ID")
    func throwingFinishesTheStream() throws {
        let first = Array("id: 7\ndata: a\n\ndata: pending\n01234567890\n".utf8)
        let second = Array("data: b\n\n".utf8)
        let expected = [Event(data: "b", id: "7")]
        var sut = EventStreamParser(maximumLineLength: 10)
        _ = try? sut.parse(first)

        let actual = try sut.parse(second)

        #expect(actual == expected)
        #expect(sut.lastEventID == "7")
    }

    @Test("The events a chunk dispatches before a line past the limit stay in the array given to parse(_:into:)")
    func eventsBeforeLineKept() {
        let input = Array("data: a\n\ndata: b\n\n01234567890\ndata: c\n\n".utf8)
        let expected = [Event(data: "a"), Event(data: "b")]
        var sut = EventStreamParser(maximumLineLength: 10)

        var actual: [Event] = []
        var actualError: LineTooLong?
        do throws(LineTooLong) {
            try sut.parse(input, into: &actual)
        } catch {
            actualError = error
        }

        #expect(actual == expected)
        #expect(actualError == LineTooLong())
    }

    @Test("A limit of zero allows only blank lines, and a negative one allows none")
    func zeroAndNegativeLimits() throws {
        let blank = Array("\n\n".utf8)
        var zero = EventStreamParser(maximumLineLength: 0)
        var negative = EventStreamParser(maximumLineLength: -1)

        let actual = try zero.parse(blank)

        #expect(actual.isEmpty)
        #expect(throws: LineTooLong()) {
            try negative.parse(blank)
        }
    }

    @Test("A stream throws exactly when its longest line is past the limit, and otherwise parses as with no limit", .tags(.randomized))
    func limitMatchesNaiveReference() async {
        let characters: [Character] = ["a", ":", " ", "é", "1"]
        let line = Gen.element(of: characters).map { $0! }.array(of: 0 ... 12).map { String($0) }
        let input = zip(line.array(of: 1 ... 6), Gen.int(in: 0 ... 16))
        await propertyCheck(count: 500, input: input) { lines, limit in
            // The naive reference: each line's length in UTF-8 bytes, compared with the limit.
            let expectedThrows = lines.contains { $0.utf8.count > limit }
            let stream = Array(lines.map { $0 + "\n" }.joined().utf8)
            var unlimited = EventStreamParser()
            let expectedEvents = (try? unlimited.parse(stream)) ?? []
            var sut = EventStreamParser(maximumLineLength: limit)

            let actual = Result { () throws(LineTooLong) in try sut.parse(stream) }

            switch actual {
            case .success(let events):
                #expect(!expectedThrows)
                #expect(events == expectedEvents)
            case .failure:
                #expect(expectedThrows)
            }
        }
    }
}
