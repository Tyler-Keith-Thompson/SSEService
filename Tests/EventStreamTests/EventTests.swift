// Each test is self-contained: it builds its own values and states its own expectations, so it
// can be copied into another file and still run. Nothing here is shared but the imports.

import EventStream
import SSEServiceTestSupport
import Testing

@Suite("Event: hand-worked cases")
struct EventTests {
    @Test("An event's type defaults to \"message\"")
    func defaultType() {
        let expected = "message"

        let actual = Event(data: "hello")

        #expect(actual.type == expected)
    }

    @Test("An event built with no arguments is an empty message with no ID or retry")
    func emptyEvent() {
        let expectedType = "message"
        let expectedData = ""

        let actual = Event()

        #expect(actual.type == expectedType)
        #expect(actual.data == expectedData)
        #expect(actual.id == nil)
        #expect(actual.retry == nil)
    }

    @Test("An event holds the type, data, ID and retry it was given")
    func storesFields() {
        let expectedType = "update"
        let expectedData = "line one\nline two"
        let expectedID = "42"
        let expectedRetry: Duration = .milliseconds(3000)

        let actual = Event(type: expectedType, data: expectedData, id: expectedID, retry: expectedRetry)

        #expect(actual.type == expectedType)
        #expect(actual.data == expectedData)
        #expect(actual.id == expectedID)
        #expect(actual.retry == expectedRetry)
    }

    @Test("An empty ID is an ID, not the absence of one")
    func emptyID() {
        let expected: String? = ""
        let withoutID = Event()

        let actual = Event(id: "")

        #expect(actual.id == expected)
        #expect(actual != withoutID)
    }

    @Test("A retry of zero is kept")
    func zeroRetry() {
        let expected: Duration? = .zero

        let actual = Event(retry: .zero)

        #expect(actual.retry == expected)
    }

    @Test("Changing a copy leaves the original alone", .tags(.copyOnWrite))
    func valueSemantics() {
        let original = Event(data: "hello")
        let expected = Event(data: "hello")

        var copy = original
        copy.data = "goodbye"

        #expect(original == expected)
        #expect(copy != original)
    }

    @Test("Events built from the same fields are equal and hash equally", .tags(.conformance))
    func hashing() {
        let first = Event(type: "update", data: "x", id: "1", retry: .seconds(1))
        let second = Event(type: "update", data: "x", id: "1", retry: .milliseconds(1000))
        let expectedCount = 1

        let actual = Set([first, second])

        #expect(first == second)
        #expect(first.hashValue == second.hashValue)
        #expect(actual.count == expectedCount)
    }
}
