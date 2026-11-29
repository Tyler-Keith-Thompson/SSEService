// Property tests against a naive reference: an event is the fields it was given, compared as a
// tuple. Each test is self-contained; see EventTests.swift.

import EventStream
import PropertyBased
import SSEServiceTestSupport
import Testing

@Suite("Event: properties")
struct EventPropertyTests {
    @Test("An event holds exactly the fields it was built from", .tags(.randomized))
    func storesFields() async {
        let text = Gen.letter.array(of: 0 ... 8).map { String($0) }
        let id = Gen.letter.array(of: 0 ... 4).map { String($0) }.optional
        let retry = Gen.int(in: 0 ... 100_000).optional
        await propertyCheck(count: 300, input: text, text, id, retry) { type, data, id, retry in
            let interval = retry.map { Duration.milliseconds($0) }

            let actual = Event(type: type, data: data, id: id, retry: interval)

            #expect(actual.type == type)
            #expect(actual.data == data)
            #expect(actual.id == id)
            #expect(actual.retry == interval)
        }
    }

    @Test("Two events are equal exactly when every field is", .tags(.randomized, .conformance))
    func equalityMatchesFields() async {
        // Few values per field, so that equal events come up often.
        let type = Gen.element(of: ["message", "update"]).map { $0! }
        let data = Gen.element(of: ["", "a"]).map { $0! }
        let id = Gen.element(of: [nil, "", "1"] as [String?]).map { $0! }
        let retry = Gen.element(of: [nil, 0, 5] as [Int?]).map { $0! }
        let fields = zip(type, data, id, retry)
        await propertyCheck(count: 300, input: fields, fields) { first, second in
            let firstEvent = Event(type: first.0, data: first.1, id: first.2, retry: first.3.map { .milliseconds($0) })
            let secondEvent = Event(type: second.0, data: second.1, id: second.2, retry: second.3.map { .milliseconds($0) })
            let expected = first.0 == second.0 && first.1 == second.1 && first.2 == second.2 && first.3 == second.3

            let actual = firstEvent == secondEvent

            #expect(actual == expected)
            if actual {
                #expect(firstEvent.hashValue == secondEvent.hashValue)
            }
        }
    }
}
