// One test per interpretation rule of the WHATWG HTML standard's "Server-sent events" section,
// each from the spec's own example where it gives one. Each test is self-contained: it builds its
// own parser and input, so it can be copied into another file and still run.

import EventStream
import SSEServiceTestSupport
import Testing

@Suite("EventStreamParser: the spec's rules")
struct EventStreamParserTests {
    @Test("A line feed ends a line")
    func lineFeed() throws {
        let input = Array("data: a\n\ndata: b\n\n".utf8)
        let expected = [Event(data: "a"), Event(data: "b")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("A carriage return alone ends a line")
    func carriageReturn() throws {
        let input = Array("data: a\r\rdata: b\r\r".utf8)
        let expected = [Event(data: "a"), Event(data: "b")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("A carriage return and line feed end one line, not two")
    func carriageReturnLineFeed() throws {
        let input = Array("data: a\r\ndata: b\r\n\r\n".utf8)
        let expected = [Event(data: "a\nb")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("One leading byte order mark is removed; a second is part of the field name")
    func byteOrderMark() throws {
        let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]
        let once = byteOrderMark + Array("data: a\n\n".utf8)
        let twice = byteOrderMark + byteOrderMark + Array("data: a\n\n".utf8)
        let expected = [Event(data: "a")]
        let expectedTwice: [Event] = []
        var sut = EventStreamParser()

        let actual = try sut.parse(once)
        sut.finish()
        let actualTwice = try sut.parse(twice)
        sut.finish()

        #expect(actual == expected)
        #expect(actualTwice == expectedTwice)
    }

    @Test("A line starting with a colon is a comment and is ignored")
    func comment() throws {
        let input = Array(": test stream\n\ndata: first event\n: a comment between fields\nid: 1\n\n".utf8)
        let expected = [Event(data: "first event", id: "1")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("The value after the colon loses one leading space, and only one")
    func leadingSpace() throws {
        let input = Array("data:test\n\ndata: test\n\ndata:  third event\n\n".utf8)
        let expected = [Event(data: "test"), Event(data: "test"), Event(data: " third event")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("A line without a colon is a field with an empty value")
    func fieldWithoutColon() throws {
        let input = Array("data\n\ndata\ndata\n\ndata:".utf8)
        let expected = [Event(data: ""), Event(data: "\n")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)
        sut.finish()

        #expect(actual == expected)
    }

    @Test("Several data lines join with line feeds")
    func multilineData() throws {
        let input = Array("data: YHOO\ndata: +2\ndata: 10\n\n".utf8)
        let expected = [Event(data: "YHOO\n+2\n10")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("The event field sets the type, which is \"message\" without one")
    func eventType() throws {
        let input = Array("event: add\ndata: 73857293\n\ndata: 2153\n\nevent:\ndata: 113411\n\n".utf8)
        let expected = [Event(type: "add", data: "73857293"), Event(data: "2153"), Event(data: "113411")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("An id containing NUL is ignored")
    func idWithNull() throws {
        let input = Array("id: 1\ndata: a\n\nid: 2\u{0}3\ndata: b\n\n".utf8)
        let expected = [Event(data: "a", id: "1"), Event(data: "b", id: "1")]
        let expectedLastEventID = "1"
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
    }

    @Test("A retry of ASCII digits sets the reconnection time; anything else is ignored")
    func retry() throws {
        let input = Array("retry: 3000\ndata: a\n\nretry: 10s\ndata: b\n\nretry: -1\nretry: \nretry: 1.5\ndata: c\n\n".utf8)
        let expected = [Event(data: "a", retry: .milliseconds(3000)), Event(data: "b"), Event(data: "c")]
        let expectedReconnectionTime: Duration = .milliseconds(3000)
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
        #expect(sut.reconnectionTime == expectedReconnectionTime)
    }

    @Test("A retry too large for Int64 clamps to Int64.max milliseconds, replacing the previous time")
    func retryOverflowClamps() throws {
        let input = Array("retry: 3000\n\nretry: 99999999999999999999\ndata: a\n\n".utf8)
        let expectedRetry: Duration = .milliseconds(Int64.max)
        let expected = [Event(data: "a", retry: expectedRetry)]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
        #expect(sut.reconnectionTime == expectedRetry)
    }

    @Test("A retry of exactly Int64.max is kept, and one more clamps to it")
    func retryAtInt64Boundary() throws {
        let input = Array("retry: 9223372036854775807\n\nretry: 9223372036854775808\n\n".utf8)
        let expected: Duration? = .milliseconds(Int64.max)
        var sut = EventStreamParser()

        _ = try sut.parse(input)

        #expect(sut.reconnectionTime == expected)
    }

    @Test("A retry of 1000 digits clamps without trapping")
    func retryThousandDigits() throws {
        let input = Array("retry: \(String(repeating: "9", count: 1000))\n\n".utf8)
        let expected: Duration? = .milliseconds(Int64.max)
        var sut = EventStreamParser()

        _ = try sut.parse(input)

        #expect(sut.reconnectionTime == expected)
    }

    @Test("Leading zeros don't count toward a retry's size")
    func retryLeadingZeros() throws {
        let input = Array("retry: \(String(repeating: "0", count: 1000))42\n\n".utf8)
        let expected: Duration? = .milliseconds(42)
        var sut = EventStreamParser()

        _ = try sut.parse(input)

        #expect(sut.reconnectionTime == expected)
    }

    @Test("A retry of digits too large for Int64 followed by a non-digit is still ignored")
    func retryOverflowWithNonDigitIgnored() throws {
        let input = Array("retry: 500\n\nretry: 99999999999999999999x\n\n".utf8)
        let expected: Duration? = .milliseconds(500)
        var sut = EventStreamParser()

        _ = try sut.parse(input)

        #expect(sut.reconnectionTime == expected)
    }

    @Test("A retry applies even when its block dispatches no event")
    func retryWithoutData() throws {
        let input = Array("retry: 500\n\n".utf8)
        let expected: [Event] = []
        let expectedReconnectionTime: Duration = .milliseconds(500)
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
        #expect(sut.reconnectionTime == expectedReconnectionTime)
    }

    @Test("A block with no data field dispatches no event")
    func emptyDataNotDispatched() throws {
        let input = Array("id: 7\n\nevent: add\n\n: only a comment\n\n".utf8)
        let expected: [Event] = []
        let expectedLastEventID = "7"
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
    }

    @Test("The last event ID carries across events until an id field changes it")
    func lastEventIDCarries() throws {
        let input = Array("data: first event\nid: 1\n\ndata: carried\n\ndata:second event\nid\n\ndata: after reset\n\n".utf8)
        let expected = [
            Event(data: "first event", id: "1"),
            Event(data: "carried", id: "1"),
            Event(data: "second event"),
            Event(data: "after reset"),
        ]
        let expectedLastEventID = ""
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
    }

    @Test("A block not followed by a blank line is discarded, and so is its id")
    func trailingBlockDiscarded() throws {
        let input = Array("data: a\nid: 1\n\ndata: b\nid: 2\n".utf8)
        let expected = [Event(data: "a", id: "1")]
        let expectedLastEventID = "1"
        var sut = EventStreamParser()

        let actual = try sut.parse(input)
        sut.finish()

        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
    }

    @Test("Unknown fields are ignored, and field names are case-sensitive")
    func unknownField() throws {
        let input = Array("foo: bar\nData: shouted\ndata: a\n\n".utf8)
        let expected = [Event(data: "a")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("Only the first colon separates the name from the value")
    func colonInValue() throws {
        let input = Array("data: a: b\n\n".utf8)
        let expected = [Event(data: "a: b")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    // Found by FuzzEventStream: U+0619 after the colon merges with it into one Character, which a
    // Character-by-Character reading would miss. The spec works on code points.
    @Test("A colon followed by a combining mark still ends the field name")
    func colonBeforeCombiningMark() throws {
        let input = Array("data:\u{0619}irst event\n\n".utf8)
        let expected = [Event(data: "\u{0619}irst event")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("A leading space followed by a combining mark is still removed, leaving the mark")
    func spaceBeforeCombiningMark() throws {
        let input = Array("data: \u{0301}x\n\n".utf8)
        let expectedScalars: [Unicode.Scalar] = ["\u{0301}", "x"]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual.count == 1)
        #expect(actual.first.map { Array($0.data.unicodeScalars) } == expectedScalars)
    }

    @Test("Invalid UTF-8 decodes to U+FFFD")
    func invalidUTF8() throws {
        let input = Array("data: ".utf8) + [0xFF, 0xE2] + Array("\n\n".utf8)
        let expected = [Event(data: "\u{FFFD}\u{FFFD}")]
        var sut = EventStreamParser()

        let actual = try sut.parse(input)

        #expect(actual == expected)
    }

    @Test("Empty input, a lone byte order mark and a lone blank line give no events")
    func emptyInputs() throws {
        let inputs: [[UInt8]] = [[], [0xEF, 0xBB, 0xBF], Array("\n".utf8), Array("\r\n".utf8)]
        let expected: [Event] = []
        let expectedLastEventID = ""
        var sut = EventStreamParser()

        var actual: [Event] = []
        for input in inputs {
            actual += try sut.parse(input)
            sut.finish()
        }

        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
        #expect(sut.reconnectionTime == nil)
    }

    @Test("A new stream discards the event the last one cut off, an undispatched id: with it, and keeps the reconnection time")
    func secondStream() throws {
        let first = Array("retry: 100\nid: 1\ndata: pending".utf8)
        let second = Array("data: b\n\n".utf8)
        let expected = [Event(data: "b")]
        let expectedReconnectionTime: Duration = .milliseconds(100)
        var sut = EventStreamParser()

        _ = try sut.parse(first)
        sut.finish()
        let actual = try sut.parse(second)

        #expect(actual == expected)
        #expect(sut.reconnectionTime == expectedReconnectionTime)
    }

    @Test("A new stream's events without an id: field carry the last event ID the previous stream ended with")
    func secondStreamKeepsLastEventID() throws {
        let first = Array("id: 7\ndata: a\n\n".utf8)
        let second = Array("data: b\n\n".utf8)
        let expected = [Event(data: "b", id: "7")]
        let expectedLastEventID = "7"
        var sut = EventStreamParser()

        _ = try sut.parse(first)
        sut.finish()
        let actual = try sut.parse(second)

        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
    }

    @Test("An empty id: in a new stream clears the last event ID it started from")
    func secondStreamClearsLastEventID() throws {
        let first = Array("id: 7\ndata: a\n\n".utf8)
        let second = Array("id\ndata: b\n\n".utf8)
        let expected = [Event(data: "b")]
        let expectedLastEventID = ""
        var sut = EventStreamParser()

        _ = try sut.parse(first)
        sut.finish()
        let actual = try sut.parse(second)

        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
    }

    @Test("A parser made with a last event ID gives it to events without an id: field and reports it before any event")
    func initialLastEventID() throws {
        let input = Array("data: a\n\nid: 8\ndata: b\n\n".utf8)
        let expected = [Event(data: "a", id: "3"), Event(data: "b", id: "8")]
        let expectedInitialLastEventID = "3"
        let expectedLastEventID = "8"
        var sut = EventStreamParser(lastEventID: "3")

        let actualInitialLastEventID = sut.lastEventID
        let actual = try sut.parse(input)

        #expect(actualInitialLastEventID == expectedInitialLastEventID)
        #expect(actual == expected)
        #expect(sut.lastEventID == expectedLastEventID)
    }

    @Test("A parser made with an empty last event ID is the default parser")
    func emptyInitialLastEventID() throws {
        let expected = EventStreamParser()

        let actual = EventStreamParser(lastEventID: "")

        #expect(actual == expected)
    }
}
