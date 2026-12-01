// A stream fed to the parser in chunks: events come out as soon as their blank line arrives, and
// whatever a chunk boundary splits (a line, a CRLF, a character of several bytes, the byte order
// mark) is held until it is whole. Each test is self-contained; see EventStreamParserTests.swift.

import EventStream
import Generators
import Sampling
import SSEServiceTestSupport
import Testing

@Suite("EventStreamParser: chunks")
struct EventStreamParserChunkTests {
    @Test("A stream split at random points gives the same events and state as parsed whole", .tags(.randomized), arguments: 0 ..< 200 as Range<UInt64>)
    func randomSplits(seed: UInt64) throws {
        // Fragments that hit every rule: each field, comments, colons, leading spaces, every line
        // ending, NUL, a byte order mark, characters of several bytes and invalid UTF-8.
        let fragments: [[UInt8]] = [
            "data", "data:", "data: ", "event: ", "id: ", "id", "retry: ", "retry:", ":", " ", "a", "12",
            "é", "👋🏽", "\u{0}", "\n", "\r", "\r\n", "\n\n", "\r\r",
        ].map { Array($0.utf8) } + [[0xEF, 0xBB, 0xBF], [0xFF], [0xE2, 0x82]]
        let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]
        var generator = Xoshiro256StarStar(seed: seed)
        var stream: [UInt8] = generator.bernoulli(0.5) ? byteOrderMark : []
        for _ in 0 ..< generator.integer(in: 0 ... 40) {
            stream += fragments[generator.integer(in: 0 ..< fragments.count)]
        }
        var cuts: [Int] = []
        for _ in 0 ..< generator.integer(in: 0 ... 24) {
            cuts.append(generator.integer(in: 0 ... stream.count))
        }
        let bounds = [0] + cuts.sorted() + [stream.count]
        let chunks = zip(bounds, bounds.dropFirst()).map { stream[$0 ..< $1] }
        var whole = EventStreamParser()
        let expected = try whole.parse(stream)
        whole.finish()
        var sut = EventStreamParser()

        var actual: [Event] = []
        for chunk in chunks {
            actual += try sut.parse(chunk)
        }
        sut.finish()

        #expect(actual == expected, "seed \(seed)")
        #expect(sut.lastEventID == whole.lastEventID, "seed \(seed)")
        #expect(sut.reconnectionTime == whole.reconnectionTime, "seed \(seed)")
    }

    @Test("A CR ending one chunk and a LF starting the next end one line, not two")
    func carriageReturnLineFeedSplit() throws {
        let chunks = [Array("data: a\r".utf8), Array("\ndata: b\r\n\r\n".utf8)]
        let expected = [Event(data: "a\nb")]
        var sut = EventStreamParser()

        var actual: [Event] = []
        for chunk in chunks {
            actual += try sut.parse(chunk)
        }

        #expect(actual == expected)
    }

    @Test("A CR ends its line at once, without waiting for the next chunk")
    func carriageReturnEndsLineAtOnce() throws {
        let input = Array("data: a\r\r".utf8)
        let expected = [Event(data: "a")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("An empty chunk between a CR and its LF leaves them one line break")
    func emptyChunkBetweenCarriageReturnAndLineFeed() throws {
        let chunks = [Array("data: a\r".utf8), [], Array("\ndata: b\n\n".utf8)]
        let expected = [Event(data: "a\nb")]
        var sut = EventStreamParser()

        var actual: [Event] = []
        for chunk in chunks {
            actual += try sut.parse(chunk)
        }

        #expect(actual == expected)
    }

    @Test("An empty chunk returns no events and changes nothing")
    func emptyChunk() throws {
        let empty: [UInt8] = []
        let rest = Array("data: a\n\n".utf8)
        let expected = [Event(data: "a")]
        let expectedEmpty: [Event] = []
        var sut = EventStreamParser()

        let actualEmpty = try sut.parse(empty)
        let actual = try sut.parse(rest)

        #expect(actualEmpty == expectedEmpty)
        #expect(actual == expected)
    }

    @Test("A line cut off by a chunk's end is held until its terminator arrives")
    func partialLineHeld() throws {
        let first = Array("data: hel".utf8)
        let second = Array("lo\n".utf8)
        let third = Array("\n".utf8)
        let expectedBeforeBlankLine: [Event] = []
        let expected = [Event(data: "hello")]
        var sut = EventStreamParser()

        let actualFirst = try sut.parse(first)
        let actualSecond = try sut.parse(second)
        let actual = try sut.parse(third)

        #expect(actualFirst == expectedBeforeBlankLine)
        #expect(actualSecond == expectedBeforeBlankLine)
        #expect(actual == expected)
    }

    @Test("A character of several bytes split between chunks decodes whole, wherever the split falls")
    func multiByteCharacterSplit() throws {
        let stream = Array("data: é👋🏽\n\n".utf8)
        let expected = [Event(data: "é👋🏽")]

        for split in 0 ... stream.count {
            var sut = EventStreamParser()

            let actual = try sut.parse(stream[..<split]) + sut.parse(stream[split...])

            #expect(actual == expected, "split at \(split)")
        }
    }

    @Test("A byte order mark split across the first chunks is still removed")
    func byteOrderMarkSplit() throws {
        let chunks: [[UInt8]] = [[0xEF], [0xBB], [0xBF] + Array("data: a\n\n".utf8)]
        let expected = [Event(data: "a")]
        var sut = EventStreamParser()

        var actual: [Event] = []
        for chunk in chunks {
            actual += try sut.parse(chunk)
        }

        #expect(actual == expected)
    }

    @Test("The start of a byte order mark that isn't completed is part of the first line")
    func byteOrderMarkPrefixKept() throws {
        let chunks: [[UInt8]] = [[0xEF, 0xBB], Array("data: a\n\n".utf8)]
        let expected: [Event] = []
        var sut = EventStreamParser()

        var actual: [Event] = []
        for chunk in chunks {
            actual += try sut.parse(chunk)
        }

        #expect(actual == expected)
    }

    @Test("A byte order mark after the stream's first line is part of a field name")
    func byteOrderMarkLaterKept() throws {
        let chunks: [[UInt8]] = [Array("\n".utf8), [0xEF, 0xBB, 0xBF] + Array("data: a\n\n".utf8)]
        let expected: [Event] = []
        var sut = EventStreamParser()

        var actual: [Event] = []
        for chunk in chunks {
            actual += try sut.parse(chunk)
        }

        #expect(actual == expected)
    }

    @Test("A stream fed one byte at a time gives the same events as parsed whole")
    func oneByteChunks() throws {
        let stream = [0xEF, 0xBB, 0xBF] + Array("id: 1\r\nretry: 20\rdata: é\r\n\r\ndata: b\n\n".utf8)
        let expected = [Event(data: "é", id: "1", retry: .milliseconds(20)), Event(data: "b", id: "1")]
        var sut = EventStreamParser()

        var actual: [Event] = []
        for byte in stream {
            actual += try sut.parse(CollectionOfOne(byte))
        }

        #expect(actual == expected)
    }

    @Test("Finishing discards the line and event in progress but keeps the last event ID, which the next stream starts from, and the reconnection time")
    func finishDiscardsBlock() throws {
        let first = Array("id: 1\nretry: 5\ndata: a\n\nid: 2\ndata: b\n".utf8)
        let second = Array("\ndata: c\n\n".utf8)
        let expected = [Event(data: "c", id: "1")]
        let expectedLastEventID = "1"
        let expectedReconnectionTime: Duration = .milliseconds(5)
        var sut = EventStreamParser()

        _ = try sut.parse(first)
        sut.finish()
        let actualLastEventID = sut.lastEventID
        let actualReconnectionTime = sut.reconnectionTime
        let actual = try sut.parse(second)

        #expect(actual == expected)
        #expect(actualLastEventID == expectedLastEventID)
        #expect(actualReconnectionTime == expectedReconnectionTime)
    }

    @Test("Finishing discards a line not yet ended")
    func finishDiscardsLine() throws {
        let first = Array("data: pend".utf8)
        let second = Array("ing\n\n".utf8)
        let expected: [Event] = []
        var sut = EventStreamParser()

        _ = try sut.parse(first)
        sut.finish()
        let actual = try sut.parse(second)

        #expect(actual == expected)
    }
}
