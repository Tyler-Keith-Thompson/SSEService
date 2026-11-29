// The module's two types, each against a model, chosen by the input's first byte (0, 1 or 2 mod 3). Event against
// a model of its four fields: after every change the event must hold what the model holds; a copy
// taken earlier must be unaffected by later changes; and the value must equal, with the same hash,
// one built from the model's fields. EventStreamParser against ParserModel (ParserModel.swift), on
// streams built from fragments or on the input's raw bytes.

import EventStream
import FuzzSupport

@main
enum FuzzEventStream {
    static func main() { runFuzzer(fuzz) }

    // A small alphabet, so values collide often, with a combining accent (alone and precomposed),
    // an emoji and a line feed so that strings span several scalars and lines.
    static let alphabet: [Character] = ["a", "B", " ", ":", "\n", "é", "e\u{301}", "\u{301}", "👋🏽"]

    static func string(_ input: inout FuzzInput) -> String {
        String((0 ..< input.int(in: 0 ... 4)).map { _ in alphabet[input.int(below: alphabet.count)] })
    }

    static func fuzz(_ input: inout FuzzInput) {
        switch input.int(below: 3) {
        case 0: fuzzEvent(&input)
        case 1: fuzzParser(&input)
        default: fuzzRawStream(&input)
        }
    }

    static func fuzzEvent(_ input: inout FuzzInput) {
        var event = Event()
        var type = "message"
        var data = ""
        var id: String?
        var retry: Duration?
        var snapshot: (Event, String, String, String?, Duration?)?

        while !input.isEmpty {
            switch input.int(below: 7) {
            case 0:
                type = string(&input)
                event.type = type
            case 1:
                data = string(&input)
                event.data = data
            case 2:
                id = string(&input)
                event.id = id
            case 3:
                id = nil
                event.id = nil
            case 4:
                retry = .milliseconds(input.int(in: 0 ... 255) * input.int(in: 0 ... 255))
                event.retry = retry
            case 5:
                retry = nil
                event.retry = nil
            default:
                snapshot = (event, type, data, id, retry)
            }
            check(event.type == type, "type \(event.type.debugDescription), model \(type.debugDescription)")
            check(event.data == data, "data \(event.data.debugDescription), model \(data.debugDescription)")
            check(event.id == id, "id \(String(describing: event.id)), model \(String(describing: id))")
            check(event.retry == retry, "retry \(String(describing: event.retry)), model \(String(describing: retry))")
            if let (copy, type, data, id, retry) = snapshot {
                check(copy.type == type && copy.data == data && copy.id == id && copy.retry == retry, "a copy changed")
            }
        }

        let rebuilt = Event(type: type, data: data, id: id, retry: retry)
        check(rebuilt == event && rebuilt.hashValue == event.hashValue, "equal events are equal values")
    }
}
