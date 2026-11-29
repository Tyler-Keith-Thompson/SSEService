// EventStreamParser against a model written straight from the spec's prose over decoded text
// rather than bytes: the stream is decoded first, split into lines on Unicode scalars, and each
// line interpreted with String operations. Streams are built from fragments that hit every rule
// (each field, comments, colons, leading spaces, every line ending, NUL, BOMs, invalid UTF-8),
// and several streams go through the same parser, so the state it keeps between them is checked
// after each one. Each stream reaches the parser in chunks of fuzz-chosen sizes, then finish(); after
// each chunk the parser must have dispatched exactly the events the model finds in the bytes so
// far, so no event waits for bytes after its blank line.

import EventStream
import FuzzSupport

/// The spec's parsing algorithm, read literally.
struct ParserModel {
    var lastEventID = ""
    var reconnectionTime: Duration?

    mutating func parse(_ bytes: [UInt8]) -> [Event] {
        var text = String(decoding: bytes, as: UTF8.self).unicodeScalars[...]
        if text.first == "\u{FEFF}" { text = text.dropFirst() }
        var lines: [String] = []
        var current = String.UnicodeScalarView()
        var index = text.startIndex
        while index < text.endIndex {
            let scalar = text[index]
            index = text.index(after: index)
            if scalar == "\r" || scalar == "\n" {
                lines.append(String(current))
                current = String.UnicodeScalarView()
                if scalar == "\r", index < text.endIndex, text[index] == "\n" {
                    index = text.index(after: index)
                }
            } else {
                current.append(scalar)
            }
        }

        var events: [Event] = []
        var type = ""
        var data = ""
        var idBuffer = ""
        var retry: Duration?
        for line in lines {
            if line.isEmpty {
                lastEventID = idBuffer
                if !data.isEmpty {
                    data.removeLast()
                    events.append(Event(type: type.isEmpty ? "message" : type, data: data, id: idBuffer.isEmpty ? nil : idBuffer, retry: retry))
                }
                type = ""
                data = ""
                retry = nil
                continue
            }
            if line.hasPrefix(":") { continue }
            let name: Substring
            var value: Substring
            if let colon = line.firstIndex(of: ":") {
                name = line[..<colon]
                value = line[line.index(after: colon)...]
                if value.hasPrefix(" ") { value = value.dropFirst() }
            } else {
                name = line[...]
                value = ""
            }
            switch name {
            case "event": type = String(value)
            case "data": data += value + "\n"
            case "id": if !value.unicodeScalars.contains("\0") { idBuffer = String(value) }
            case "retry":
                if !value.isEmpty, value.unicodeScalars.allSatisfy({ ("0" ... "9").contains($0) }), let milliseconds = Int64(value) {
                    retry = .milliseconds(milliseconds)
                    reconnectionTime = retry
                }
            default: break
            }
        }
        return events
    }
}

extension FuzzEventStream {
    static let fragments: [[UInt8]] = [
        "data", "data:", "data: ", "event", "event:", "id", "id:", "id: ", "retry", "retry:", "retry: ",
        "Data", "foo", ":", " ", "a", "1", "12", "x y", "é", "\u{0}", "\n", "\r", "\r\n", "\n\n",
    ].map { Array($0.utf8) } + [[0xEF, 0xBB, 0xBF], [0xFF], [0xE2, 0x82], [0xC3]]

    static func fuzzParser(_ input: inout FuzzInput) {
        var parser = EventStreamParser()
        var model = ParserModel()
        while !input.isEmpty {
            let stream = (0 ..< input.int(in: 0 ... 24)).flatMap { _ in fragments[input.int(below: fragments.count)] }
            // The stream goes to the parser in chunks of fuzz-chosen sizes, empty ones included;
            // once the input runs out, the rest is one chunk.
            var actual: [Event] = []
            var offset = 0
            while offset < stream.count {
                let size = input.isEmpty ? stream.count - offset : min(input.int(in: 0 ... 8), stream.count - offset)
                actual += parser.parse(stream[offset ..< offset + size])
                offset += size
                var prefixModel = model
                let dispatched = prefixModel.parse(Array(stream[..<offset]))
                check(actual == dispatched, "events \(actual) after \(offset) bytes, model \(dispatched) for \(stream)")
            }
            parser.finish()
            let expected = model.parse(stream)
            check(actual == expected, "events \(actual), model \(expected) for \(stream)")
            check(parser.lastEventID == model.lastEventID, "last event ID \(parser.lastEventID.debugDescription), model \(model.lastEventID.debugDescription)")
            check(parser.reconnectionTime == model.reconnectionTime, "reconnection time \(String(describing: parser.reconnectionTime)), model \(String(describing: model.reconnectionTime))")
        }
    }
}
